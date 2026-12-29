//! Frame 0 owns composition. Workers only see immutable requests.
mod layout;
mod learning;
mod native;

use boxime_ai::{AiTask, AiWorker};
use boxime_core::{
    BoximeResult, Candidate, CandidateKind, CandidateSource, EngineConfig, EngineSnapshot,
    FrameStage, GenerationId, InputMode, KeyInput, PinnedSyllable,
};
use boxime_decoder::{DecodeResult, decode_english, decode_qwerty, decode_t9};
use boxime_lexicon::MmapLexicon;
use boxime_ranker::{CandidateRanker, RankContext, StaticLm, apply_batching};
use boxime_rime::RimeWorker;
pub use layout::{layout_spec, theme_palette};
use learning::Learning;
use std::{
    collections::HashSet,
    path::Path,
    sync::Arc,
    time::{Instant, SystemTime, UNIX_EPOCH},
};

fn is_cjk_ideograph(ch: char) -> bool {
    matches!(
        ch as u32,
        0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xF900..=0xFAFF
            | 0x20000..=0x2A6DF
            | 0x2A700..=0x2B73F
            | 0x2B740..=0x2B81F
            | 0x2B820..=0x2CEAF
    )
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

pub struct BoximeEngine {
    cfg: EngineConfig,
    mode: InputMode,
    lexicon: Option<Arc<MmapLexicon>>,
    static_lm: Option<Arc<StaticLm>>,
    user_lm: Learning,
    rime: Option<RimeWorker>,
    native_ready: bool,
    native_generation: GenerationId,
    native_replies: std::collections::VecDeque<crossbeam_channel::Receiver<boxime_rime::Reply>>,
    ai: Option<AiWorker>,
    custom_ai: bool,
    raw_input: String,
    pinned: Vec<PinnedSyllable>,
    single_batch: usize,
    left_context: String,
    history: Vec<String>,
    generation: GenerationId,
    // Both frames start from decoder scores in the exact order submitted to AI.
    last_fast_candidates: Vec<Candidate>,
    last_snapshot: EngineSnapshot,
    page_prefix: usize,
}

impl BoximeEngine {
    pub fn open(
        cfg: EngineConfig,
        lexicon: Option<&Path>,
        lm: Option<&Path>,
        user_db: Option<&Path>,
        rime_shared: Option<&Path>,
        rime_user: Option<&Path>,
    ) -> BoximeResult<Self> {
        let mut engine = Self::new(
            cfg,
            lexicon.map(MmapLexicon::open).transpose()?.map(Arc::new),
            lm.map(StaticLm::open).transpose()?.map(Arc::new),
            user_db,
        )?;
        if let (Some(shared), Some(user)) = (rime_shared, rime_user) {
            engine.deploy(shared, user)?;
        }
        Ok(engine)
    }

    pub fn new(
        cfg: EngineConfig,
        lexicon: Option<Arc<MmapLexicon>>,
        static_lm: Option<Arc<StaticLm>>,
        user_db: Option<&Path>,
    ) -> BoximeResult<Self> {
        let mode = InputMode::PinyinQwerty;
        let generation = GenerationId::default();
        Ok(Self {
            ai: Self::default_ai(&cfg)?,
            custom_ai: false,
            cfg,
            last_snapshot: EngineSnapshot::empty(generation, mode.clone()),
            mode,
            lexicon,
            static_lm,
            user_lm: Learning::open(user_db)?,
            rime: None,
            native_ready: false,
            native_generation: generation,
            native_replies: Default::default(),
            generation,
            raw_input: String::new(),
            pinned: vec![],
            single_batch: 0,
            left_context: String::new(),
            history: vec![],
            last_fast_candidates: vec![],
            page_prefix: 0,
        })
    }

    fn default_ai(_cfg: &EngineConfig) -> BoximeResult<Option<AiWorker>> {
        // Never spawn a mock/heuristic predictor in production. Real neural
        // inference is attached explicitly via `with_ai_worker` once a verified
        // model manifest has been loaded.
        Ok(None)
    }

    fn can_predict_next_word(&self, allow_nwp: bool) -> bool {
        allow_nwp
            && self.raw_input.is_empty()
            && matches!(self.mode, InputMode::PinyinQwerty | InputMode::PinyinT9)
            && self.left_context.chars().last().is_some_and(is_cjk_ideograph)
    }

    /// Supply a worker with a device-specific backend and deadline before typing.
    pub fn with_ai_worker(mut self, worker: AiWorker) -> Self {
        self.ai = Some(worker);
        self.custom_ai = true;
        self
    }

    pub fn snapshot(&self) -> &EngineSnapshot {
        &self.last_snapshot
    }
    pub fn pinned(&self) -> &[PinnedSyllable] {
        &self.pinned
    }

    fn advance(&mut self) {
        self.generation = self.generation.next();
        if let Some(ai) = &self.ai {
            ai.cancel_before(self.generation);
        }
        self.page_prefix = 0;
    }

    fn clear(&mut self) {
        self.raw_input.clear();
        self.pinned.clear();
        self.single_batch = 0;
        self.last_fast_candidates.clear();
    }

    pub fn set_mode(&mut self, mode: InputMode) -> EngineSnapshot {
        let start = Instant::now();
        self.advance();
        self.clear();
        self.mode = mode;
        self.native_ready = false;
        self.native_generation = self.generation;
        self.native_replies.clear();
        if let InputMode::RimeNative { schema_id } = &self.mode {
            return self.select_schema(schema_id.clone(), start);
        }
        self.fast(None, false, start)
    }

    pub fn update_config(&mut self, cfg: EngineConfig) -> BoximeResult<EngineSnapshot> {
        let start = Instant::now();
        if !self.custom_ai
            && (self.cfg.npu_enabled != cfg.npu_enabled
                || self.cfg.npu_timeout_ms != cfg.npu_timeout_ms)
        {
            self.ai = Self::default_ai(&cfg)?;
        }
        self.cfg = cfg;
        self.advance();
        self.single_batch = 0;
        Ok(self.fast(None, false, start))
    }

    pub fn reset_user_learning(&mut self) -> BoximeResult<()> {
        self.user_lm.reset()?;
        self.advance();
        self.single_batch = 0;
        self.fast(None, false, Instant::now());
        Ok(())
    }

    fn set_context(&mut self, context: String) {
        self.user_lm.check_context(&context);
        if self.left_context != context {
            self.history = context
                .split_whitespace()
                .rev()
                .take(3)
                .map(str::to_owned)
                .collect();
            self.history.reverse();
            self.left_context = context;
        }
    }

    fn commit(&mut self, text: &str, learn: bool) {
        if text.is_empty() {
            return;
        }
        if learn {
            let prev = self.history.last().map_or("", String::as_str);
            self.user_lm.commit(prev, text, now_ms());
        } else {
            self.user_lm.check_context("");
        }
        self.left_context.push_str(text);
        self.history.push(text.into());
        if self.history.len() > 3 {
            self.history.remove(0);
        }
    }

    fn select(&mut self, index: usize) -> Option<String> {
        let c = self.last_snapshot.candidates.get(index)?;
        let n = c.consumed_len;
        if !self.raw_input.is_char_boundary(n) {
            return None;
        }
        let text = c.text.clone();
        self.raw_input.drain(..n);
        self.pinned.retain_mut(|pin| {
            if pin.raw_start < n {
                return false;
            }
            pin.raw_start -= n;
            pin.raw_end -= n;
            true
        });
        self.commit(&text, true);
        Some(text)
    }

    pub fn handle_input(&mut self, input: KeyInput) -> EngineSnapshot {
        use KeyInput::*;
        let start = Instant::now();
        self.advance();
        if matches!(self.mode, InputMode::RimeNative { .. }) {
            return self.native_input(input, start);
        }
        let mut committed = None;
        let mut allow_nwp = false;
        if !matches!(input, LoadMoreSingles) {
            self.single_batch = 0;
        }
        match input {
            Char { ch } => self.raw_input.push(ch),
            T9Digit { digit: d @ 2..=9 } => self.raw_input.push((b'0' + d) as char),
            T9Digit { .. } => {}
            Segment => {
                if !self.raw_input.is_empty() && !self.raw_input.ends_with('\'') {
                    self.raw_input.push('\'');
                }
            }
            Backspace => {
                if self.raw_input.pop().is_some() {
                    self.pinned.retain(|p| p.raw_end <= self.raw_input.len());
                } else {
                    self.user_lm.undo(now_ms(), self.cfg.undo_window_ms);
                    self.left_context.pop();
                    self.set_context_after_delete();
                }
            }
            Clear => self.clear(),
            SelectCandidate { index } => {
                committed = self.select(index);
                allow_nwp = committed.is_some() && self.raw_input.is_empty();
            }
            DemoteCandidate { index } => {
                if let Some(c) = self.last_snapshot.candidates.get(index) {
                    let word = c.text.clone();
                    let prev = self.history.last().map_or("", String::as_str);
                    self.user_lm.demote(prev, &word, now_ms());
                }
            }
            SelectPossibleSyllable { index } => {
                if let Some(s) = self.last_snapshot.possible_syllables.get(index).cloned() {
                    self.pinned
                        .retain(|p| p.raw_end <= s.raw_start || p.raw_start >= s.raw_end);
                    self.pinned.push(PinnedSyllable {
                        raw_start: s.raw_start,
                        raw_end: s.raw_end,
                        syllable: s.syllable,
                    });
                }
            }
            LoadMoreSingles => {
                self.page_prefix = self.last_snapshot.candidates.len();
                if self.last_snapshot.has_more_singles {
                    self.single_batch = self.single_batch.saturating_add(1);
                }
            }
            SetContext { left_context } => {
                self.set_context(left_context);
                allow_nwp = true;
            }
            Space if !self.raw_input.is_empty() && !self.last_snapshot.candidates.is_empty() => {
                committed = self.select(0);
                allow_nwp = committed.is_some() && self.raw_input.is_empty();
            }
            Enter if !self.raw_input.is_empty() && self.mode == InputMode::PinyinT9 => {
                // Commercial T9 invariant: Enter while composing commits composed
                // Chinese text, never raw keypad digits like "64426".
                committed = self.commit_all_t9();
                allow_nwp = committed.is_some();
            }
            Space | Enter | CommitText { .. } | CommitPair { .. } => {
                let text = match input {
                    Space if self.raw_input.is_empty() => " ".into(),
                    Enter if self.raw_input.is_empty() => "\n".into(),
                    CommitText { text } => text,
                    CommitPair { open, close } => open + &close,
                    _ => std::mem::take(&mut self.raw_input),
                };
                self.clear();
                self.commit(&text, false);
                committed = Some(text);
            }
        }
        self.fast(committed, allow_nwp, start)
    }

    fn commit_all_t9(&mut self) -> Option<String> {
        let mut out = String::new();
        for _ in 0..16 {
            if self.raw_input.is_empty() {
                break;
            }
            if let Some(piece) = self.select(0) {
                out.push_str(&piece);
                if !self.raw_input.is_empty() {
                    let decoded = self.decode();
                    self.last_fast_candidates = decoded.candidates;
                    let (ranked, _) = self.ranked(&[]);
                    self.last_snapshot.candidates = ranked;
                }
            } else {
                let fallback = boxime_decoder::lattice::t9_digits_to_pinyin(&self.raw_input);
                self.clear();
                if !fallback.is_empty() {
                    self.commit(&fallback, false);
                    out.push_str(&fallback);
                }
                break;
            }
        }
        if !self.raw_input.is_empty() {
            self.clear();
        }
        (!out.is_empty()).then_some(out)
    }

    fn set_context_after_delete(&mut self) {
        if let Some(word) = self.history.last_mut() {
            word.pop();
            if word.is_empty() {
                self.history.pop();
            }
        }
    }

    fn decode(&self) -> DecodeResult {
        if self.raw_input.is_empty() {
            return DecodeResult::default();
        }
        let Some(lex) = &self.lexicon else {
            // Preserve literal English input even on a dictionary-free install.
            let mut out = DecodeResult::default();
            if self.mode == InputMode::English && self.cfg.english_raw_head {
                out.candidates.push(Candidate {
                    id: 0,
                    text: self.raw_input.clone(),
                    comment: None,
                    pinyin: Some(self.raw_input.clone()),
                    consumed_len: self.raw_input.len(),
                    syllable_count: 0,
                    score: 0.,
                    kind: CandidateKind::Raw,
                    source: CandidateSource::LatticeDecoder,
                    is_abbreviation: false,
                    is_pinned_emoji: false,
                    user_preference: 0.,
                });
            }
            return out;
        };
        let raw = &self.raw_input;
        match self.mode {
            InputMode::PinyinQwerty => {
                // An indexed consonant sequence is deliberate shorthand. A
                // one-key correction to a frequent vowel would bury it.
                let mut cfg = self.cfg.clone();
                if cfg.enable_abbreviation
                    && self.pinned.is_empty()
                    && raw.len() >= 2
                    && raw.bytes().all(|c| {
                        c.is_ascii_alphabetic() && !b"aeiouv".contains(&c.to_ascii_lowercase())
                    })
                    && !lex
                        .lookup_abbrev(raw.to_ascii_lowercase().as_bytes(), 1)
                        .is_empty()
                {
                    cfg.enable_typo_correction = false;
                }
                decode_qwerty(lex, raw, &self.pinned, &cfg, self.single_batch)
            }
            InputMode::PinyinT9 => decode_t9(lex, raw, &self.pinned, &self.cfg, self.single_batch),
            InputMode::English => decode_english(lex, raw, &self.cfg),
            InputMode::RimeNative { .. } => unreachable!(),
        }
    }

    fn ranked(&mut self, scores: &[f32]) -> (Vec<Candidate>, bool) {
        let mut candidates = self.last_fast_candidates.clone();
        let words: Vec<_> = self.history.iter().map(String::as_str).collect();
        let now = now_ms();
        self.user_lm
            .preferences(&mut candidates, words.last().copied(), now);
        // Prefix scores omit the cost of the remaining input. Never compare
        // them directly to complete paths, especially for long sentences.
        let full = candidates.partition_point(|c| c.consumed_len == self.raw_input.len());
        let mut ctx = RankContext {
            context_words: &words,
            static_lm: self.static_lm.as_deref(),
            now_ms: now,
            ai_scores: scores,
            has_full_parse: candidates[..full].iter().any(|c| !c.is_abbreviation),
            is_short_t9: self.mode == InputMode::PinyinT9
                && self.raw_input.len() <= self.cfg.t9_abbrev_max_len,
            ..Default::default()
        };
        let ranker = CandidateRanker::default();
        ranker.rank(&mut candidates[..full], &ctx);
        ctx.ai_scores = scores.get(full..).unwrap_or_default();
        ranker.rank(&mut candidates[full..], &ctx);

        if self.page_prefix > 0 {
            let prefix = &self.last_snapshot.candidates[..self.page_prefix];
            let shown: HashSet<_> = prefix.iter().map(|c| c.id).collect();
            candidates.retain(|c| !shown.contains(&c.id));
            candidates.splice(..0, prefix.iter().cloned());
        }
        apply_batching(&candidates, &self.cfg, self.single_batch + 1)
    }

    fn fast(&mut self, committed: Option<String>, allow_nwp: bool, start: Instant) -> EngineSnapshot {
        if matches!(self.mode, InputMode::RimeNative { .. }) {
            return self.native_snapshot(None, committed, start);
        }
        let decoded = self.decode();
        self.last_fast_candidates = decoded.candidates;
        let (candidates, more) = self.ranked(&[]);
        let mut frame = EngineSnapshot::empty(self.generation, self.mode.clone());
        frame.raw_input.clone_from(&self.raw_input);
        frame.preedit = self.resolve_preedit(&candidates, &decoded.preedit);
        frame.candidates = candidates;
        frame.has_more_singles = more || decoded.has_more_singles;
        frame.possible_syllables = decoded.possible_syllables;
        frame.committed_text = committed;
        if !self.raw_input.is_empty() {
            frame.backend_tag = if self.lexicon.is_some() {
                "decoder"
            } else {
                "literal"
            }
            .into();
        }
        if self.cfg.npu_enabled
            && let Some(ai) = &self.ai
            && (!self.last_fast_candidates.is_empty() || self.can_predict_next_word(allow_nwp))
        {
            ai.submit(AiTask {
                generation: self.generation,
                context: self.left_context.clone(),
                candidates: self
                    .last_fast_candidates
                    .iter()
                    .map(|c| c.text.clone())
                    .collect(),
            });
        }
        self.publish(frame, start)
    }

    fn publish(&mut self, mut frame: EngineSnapshot, start: Instant) -> EngineSnapshot {
        self.last_snapshot = frame.clone();
        frame.latency_us += start.elapsed().as_micros() as u64;
        self.last_snapshot.latency_us = frame.latency_us;
        frame
    }

    pub fn poll_ai_frame(&mut self) -> Option<EngineSnapshot> {
        let result = self.ai.as_ref()?.try_recv()?;
        if result.generation != self.generation || !self.cfg.npu_enabled {
            return None;
        }
        let start = Instant::now();
        let mut frame = self.last_snapshot.clone();
        frame.stage = FrameStage::AiRefinedFrame1;
        // A commit is an edge-triggered editor operation, never replay it.
        frame.committed_text = None;
        frame.backend_tag = result.backend_name;
        frame.latency_us = result.latency_us;
        if self.raw_input.is_empty() {
            if !self.can_predict_next_word(true) {
                return None;
            }
            frame.candidates = result
                .predictions
                .into_iter()
                .enumerate()
                .map(|(i, text)| Candidate {
                    id: i as u64,
                    text,
                    comment: None,
                    pinyin: None,
                    consumed_len: 0,
                    syllable_count: 0,
                    score: -(i as f32),
                    kind: CandidateKind::Prediction,
                    source: CandidateSource::NeuralNwp,
                    is_abbreviation: false,
                    is_pinned_emoji: false,
                    user_preference: 0.,
                })
                .collect();
        } else if self.last_fast_candidates.is_empty() {
            return None;
        } else {
            frame.candidates = self.ranked(&result.rescores).0;
            frame.preedit = self.resolve_preedit(&frame.candidates, &self.last_snapshot.preedit);
        }
        Some(self.publish(frame, start))
    }

    fn resolve_preedit(&self, candidates: &[Candidate], fallback: &str) -> String {
        if self.raw_input.is_empty() {
            return String::new();
        }
        if self.mode == InputMode::English {
            return self.raw_input.clone();
        }
        let t9 = self.mode == InputMode::PinyinT9;
        let mut out = if let Some(head) = candidates.first()
            && let Some(py) = head.pinyin.as_deref()
            && !py.is_empty()
        {
            if head.consumed_len >= self.raw_input.len() {
                py.to_string()
            } else if self.raw_input.is_char_boundary(head.consumed_len) {
                let tail = self.raw_input[head.consumed_len..].trim_start_matches('\'');
                let tail_py = if t9 {
                    boxime_decoder::lattice::t9_digits_to_pinyin(tail)
                } else {
                    tail.to_string()
                };
                if !tail_py.is_empty() {
                    format!("{py}'{tail_py}")
                } else {
                    py.to_string()
                }
            } else {
                py.to_string()
            }
        } else if !fallback.is_empty() {
            if t9 && fallback.bytes().any(|b| (b'2'..=b'9').contains(&b)) {
                boxime_decoder::lattice::t9_digits_to_pinyin(fallback)
            } else {
                fallback.to_string()
            }
        } else if t9 {
            boxime_decoder::lattice::t9_digits_to_pinyin(&self.raw_input)
        } else {
            self.raw_input.clone()
        };
        if !self.pinned.is_empty() {
            let mut segs: Vec<String> = out.split('\'').map(String::from).collect();
            for (idx, pin) in self.pinned.iter().enumerate() {
                if idx < segs.len() {
                    segs[idx] = pin.syllable.to_ascii_lowercase();
                }
            }
            out = segs.join("'");
        }
        out
    }
}
