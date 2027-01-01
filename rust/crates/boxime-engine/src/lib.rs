//! Frame 0 owns composition. Workers only see immutable requests.
pub mod conversion;
mod emoji;
mod layout;
mod learning;
mod native;
mod personal;
mod revision;

use boxime_ai::{AiBackend, AiTask, AiTaskMode, AiWorker, BoximeLmBackend, QnnHtpConfig};
use boxime_core::{
    BoximeResult, Candidate, CandidateKind, CandidateSource, EngineConfig, EngineSnapshot,
    FrameStage, GenerationId, InputMode, KeyInput, PinnedSyllable, SessionPrivacy,
};
pub use boxime_decoder::Shuangpin;
use boxime_decoder::{DecodeResult, decode_english, decode_qwerty, decode_t9};
use boxime_lexicon::MmapLexicon;
use boxime_ranker::{CandidateRanker, RankContext, StaticLm, apply_batching};
use boxime_rime::RimeWorker;
use emoji::EmojiMap;
pub use layout::{layout_spec, theme_palette};
use learning::Learning;
use parking_lot::Mutex as FastMutex;
use serde::Serialize;
use std::{
    collections::HashSet,
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

#[derive(Debug, Clone, Serialize)]
pub struct AiStatus {
    pub state: String,
    pub backend: String,
    pub model_dir: String,
    pub has_static_lm: bool,
    pub load_ms: Option<u64>,
    pub last_inference_us: Option<u64>,
    pub error: Option<String>,
}

struct AiLoadSlot {
    status: AiStatus,
    pending_worker: Option<AiWorker>,
    pending_lm: Option<Arc<StaticLm>>,
}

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
    shuangpin: Option<Shuangpin>,
    mode: InputMode,
    lexicon: Option<Arc<MmapLexicon>>,
    emoji_map: EmojiMap,
    static_lm: Option<Arc<StaticLm>>,
    user_lm: Learning,
    personal: personal::PersonalIndex,
    revision: revision::Revision,
    recent_commit: Option<revision::RecentCommit>,
    privacy: SessionPrivacy,
    rime: Option<RimeWorker>,
    native_ready: bool,
    native_generation: GenerationId,
    native_replies: std::collections::VecDeque<crossbeam_channel::Receiver<boxime_rime::Reply>>,
    ai: Option<AiWorker>,
    ai_slot: Arc<FastMutex<AiLoadSlot>>,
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
        let user_lm = Learning::open(user_db)?;
        let personal = personal::PersonalIndex::build(&user_lm.entries()?);
        let generation = GenerationId::default();
        let has_static_lm = static_lm.is_some();
        Ok(Self {
            ai: Self::default_ai(&cfg)?,
            ai_slot: Arc::new(FastMutex::new(AiLoadSlot {
                status: AiStatus {
                    state: "idle".into(),
                    backend: String::new(),
                    model_dir: String::new(),
                    has_static_lm,
                    load_ms: None,
                    last_inference_us: None,
                    error: None,
                },
                pending_worker: None,
                pending_lm: None,
            })),
            custom_ai: false,
            shuangpin: Shuangpin::parse(&cfg.shuangpin),
            cfg,
            last_snapshot: EngineSnapshot::empty(generation, mode.clone()),
            mode,
            lexicon,
            emoji_map: EmojiMap::builtin(),
            static_lm,
            privacy: SessionPrivacy::Normal,
            user_lm,
            personal,
            revision: Default::default(),
            recent_commit: None,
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
        self.privacy == SessionPrivacy::Normal
            && allow_nwp
            && self.cfg.enable_prediction
            && self.raw_input.is_empty()
            && matches!(self.mode, InputMode::PinyinQwerty | InputMode::PinyinT9)
            && self
                .left_context
                .chars()
                .last()
                .is_some_and(is_cjk_ideograph)
    }

    /// Supply a worker with a device-specific backend and deadline before typing.
    pub fn with_ai_worker(mut self, worker: AiWorker) -> Self {
        self.ai = Some(worker);
        self.custom_ai = true;
        {
            let mut slot = self.ai_slot.lock();
            slot.status.state = "ready".into();
            slot.status.backend = "custom".into();
            slot.status.error = None;
        }
        self
    }

    pub fn validate_model_dir(dir: &Path) -> bool {
        let lm = dir.join("daily.bxlm");
        let neural = dir.join("manifest.json").is_file();
        (neural || lm.is_file())
            && (!lm.is_file() || StaticLm::open(&lm).is_ok())
            && (!neural || BoximeLmBackend::validate_files(dir, &QnnHtpConfig::default()).is_ok())
    }

    pub fn attach_ai_model_async(&mut self, model_dir: PathBuf, ort_library: Option<PathBuf>) {
        let lm = model_dir.join("daily.bxlm");
        let optional_lm = (self.static_lm.is_none() && lm.is_file()).then_some(lm);
        self.load_models(Some(model_dir), optional_lm, ort_library);
    }

    pub fn replace_models(
        &mut self,
        model_dir: Option<PathBuf>,
        lm: Option<PathBuf>,
        ort_library: Option<PathBuf>,
    ) {
        self.static_lm = None;
        self.load_models(model_dir, lm, ort_library);
    }

    fn load_models(
        &mut self,
        model_dir: Option<PathBuf>,
        lm: Option<PathBuf>,
        ort_library: Option<PathBuf>,
    ) {
        // A detached loader may finish after uninstall. A fresh slot prevents it
        // from publishing its worker or status into the new configuration.
        self.ai = None;
        self.custom_ai = false;
        let loading = model_dir.is_some() || lm.is_some();
        self.ai_slot = Arc::new(FastMutex::new(AiLoadSlot {
            status: AiStatus {
                state: if loading { "loading" } else { "idle" }.into(),
                backend: String::new(),
                model_dir: model_dir
                    .as_deref()
                    .unwrap_or_else(|| Path::new(""))
                    .display()
                    .to_string(),
                has_static_lm: self.static_lm.is_some(),
                error: None,
                load_ms: None,
                last_inference_us: None,
            },
            pending_worker: None,
            pending_lm: None,
        }));
        if !loading {
            return;
        }
        let slot = self.ai_slot.clone();
        let timeout = Duration::from_millis(self.cfg.npu_timeout_ms.max(80));
        let result = std::thread::Builder::new()
            .name("boxime-ai-loader".into())
            .spawn(move || {
                let start = Instant::now();
                let outcome = (|| -> BoximeResult<_> {
                    if let Some(path) = lm {
                        let mapped = StaticLm::open(path)?;
                        slot.lock().pending_lm = Some(Arc::new(mapped));
                    }
                    let Some(dir) = model_dir else {
                        return Ok(None);
                    };
                    let mut backend = BoximeLmBackend::open(
                        &dir,
                        ort_library.as_deref(),
                        QnnHtpConfig::default(),
                    )?;
                    // Validate one real execution before reporting the backend ready.
                    backend.warmup_context("日")?;
                    backend.truncate_kv_cache(0)?;
                    let name = backend.backend_info().name;
                    Ok(Some((name, AiWorker::spawn(backend, timeout)?)))
                })();
                let mut guard = slot.lock();
                guard.status.load_ms = Some(start.elapsed().as_millis() as u64);
                match outcome {
                    Ok(Some((name, worker))) => {
                        guard.status.state = "ready".into();
                        guard.status.backend = name;
                        guard.pending_worker = Some(worker);
                    }
                    Ok(None) => guard.status.state = "idle".into(),
                    Err(error) => {
                        guard.status.state = "error".into();
                        guard.status.error = Some(error.to_string());
                    }
                }
            });
        if let Err(error) = result {
            let mut slot = self.ai_slot.lock();
            slot.status.state = "error".into();
            slot.status.error = Some(error.to_string());
        }
    }

    fn sync_loaded_ai(&mut self) {
        if let Some(mut slot) = self.ai_slot.try_lock() {
            if let Some(lm) = slot.pending_lm.take() {
                self.static_lm = Some(lm);
            }
            if let Some(worker) = slot.pending_worker.take() {
                self.ai = Some(worker);
                self.custom_ai = true;
            }
        }
    }

    pub fn ai_status(&mut self) -> AiStatus {
        self.sync_loaded_ai();
        let mut status = self.ai_slot.lock().status.clone();
        status.has_static_lm = self.static_lm.is_some();
        if let Some(worker) = &self.ai {
            let (name, latency, paused) = worker.diagnostics();
            status.backend = name;
            status.last_inference_us = latency;
            if paused {
                status.state = "paused".into();
            }
        }
        status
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
        self.recent_commit = None;
        self.revision = Default::default();
        self.personal.partial = None;
        self.raw_input.clear();
        self.pinned.clear();
        self.single_batch = 0;
        self.last_fast_candidates.clear();
    }

    pub fn set_mode(&mut self, mode: InputMode) -> EngineSnapshot {
        let start = Instant::now();
        self.advance();
        self.clear();
        self.mode = if self.privacy != SessionPrivacy::Normal
            && matches!(mode, InputMode::RimeNative { .. })
        {
            // Third-party schemas may have their own learning and history.
            InputMode::PinyinQwerty
        } else {
            mode
        };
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
        if cfg.shuangpin != self.cfg.shuangpin {
            self.shuangpin = Shuangpin::parse(&cfg.shuangpin);
            if self.mode == InputMode::PinyinQwerty {
                self.pinned.clear();
                self.revision = Default::default();
            }
        }
        self.cfg = cfg;
        self.advance();
        self.single_batch = 0;
        Ok(self.fast(None, false, start))
    }

    pub fn reset_user_learning(&mut self) -> BoximeResult<()> {
        self.user_lm.reset()?;
        self.recent_commit = None;
        self.personal = personal::PersonalIndex::build(&self.user_lm.entries()?);
        self.history.clear();
        self.left_context.clear();
        self.advance();
        if let Some(worker) = &self.ai {
            worker.reset_context(self.generation);
        }
        self.single_batch = 0;
        self.fast(None, false, Instant::now());
        Ok(())
    }

    /// Hot-reloads the compiled `.bxlex` dictionary and optional OpenCC emoji
    /// mapping (`opencc/emoji_word.txt`) on the live engine without restarting.
    pub fn reload_lexicon(
        &mut self,
        lexicon: Option<&Path>,
        emoji_file: Option<&Path>,
    ) -> BoximeResult<()> {
        if let Some(path) = lexicon {
            let loaded = MmapLexicon::open(path)?;
            self.lexicon = Some(Arc::new(loaded));
        }
        self.emoji_map = EmojiMap::load_with_opencc(emoji_file);
        self.advance();
        self.clear();
        self.fast(None, false, Instant::now());
        Ok(())
    }

    fn set_context(&mut self, context: String) {
        if self.privacy != SessionPrivacy::Normal {
            return;
        }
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
        if text.is_empty() || self.privacy != SessionPrivacy::Normal {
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
        let reading = c.pinyin.clone();
        self.remember_selection(index);
        self.raw_input.drain(..n);
        self.pinned.retain_mut(|pin| {
            if pin.raw_start < n {
                return false;
            }
            pin.raw_start -= n;
            pin.raw_end -= n;
            true
        });
        self.collect_segment(&text, reading);
        self.commit(&text, true);
        Some(text)
    }

    pub fn handle_input(&mut self, input: KeyInput) -> EngineSnapshot {
        use KeyInput::*;
        let start = Instant::now();
        self.advance();
        if !matches!(input, SetContext { .. } | RequestIdlePrediction) {
            self.recent_commit = None;
        }
        if let BeginSession { privacy } = input {
            if let Some(worker) = &self.ai {
                worker.reset_context(self.generation);
            }
            self.privacy = privacy;
            self.clear();
            self.history.clear();
            self.left_context.clear();
            self.user_lm.check_context("");
            self.native_replies.clear();
            self.native_ready = false;
            if matches!(self.mode, InputMode::RimeNative { .. }) {
                self.mode = InputMode::PinyinQwerty;
            }
            return self.publish(
                EngineSnapshot::empty(self.generation, self.mode.clone()),
                start,
            );
        }
        if self.privacy == SessionPrivacy::Password {
            // Output is a one-shot edge. Even snapshot() must not retain it.
            let mut frame = EngineSnapshot::empty(self.generation, self.mode.clone());
            self.last_snapshot = frame.clone();
            frame.committed_text = match input {
                Char { ch } => Some(ch.to_string()),
                T9Digit { digit: d @ 0..=9 } => Some(d.to_string()),
                Space => Some(" ".into()),
                Enter => Some("\n".into()),
                CommitText { text } => Some(text),
                CommitPair { open, close } => Some(open + &close),
                _ => None,
            };
            return frame;
        }
        if matches!(self.mode, InputMode::RimeNative { .. }) {
            return self.native_input(input, start);
        }
        if let Some(frame) = self.revision_event(&input, start) {
            return frame;
        }
        let mut committed = None;
        let mut allow_nwp = false;
        let mut force_idle_predict = false;
        if !matches!(input, LoadMoreSingles) {
            self.single_batch = 0;
        }
        match input {
            BeginSession { .. } | EditSyllable { .. } | UndoRevision => unreachable!(),
            Char { ch } => self.raw_input.push(ch),
            T9Digit { digit: d @ 2..=9 } => self.raw_input.push((b'0' + d) as char),
            T9Digit { .. } => {}
            Segment => {
                if !self.raw_input.is_empty() && !self.raw_input.ends_with('\'') {
                    self.raw_input.push('\'');
                }
            }
            Backspace => {
                self.personal.partial = None;
                // Always clear the rightmost manual segmentation first (pinned sidebar
                // syllable or explicit pinyin `'` delimiter), deleting raw keys only
                // once no manual segmentation remains.
                let last_pin_end = self.pinned.last().map(|p| p.raw_end);
                let last_sep_idx =
                    matches!(self.mode, InputMode::PinyinT9 | InputMode::PinyinQwerty)
                        .then(|| self.raw_input.rfind('\''))
                        .flatten();
                match (last_pin_end, last_sep_idx) {
                    (Some(pin_end), Some(sep_idx)) if sep_idx >= pin_end => {
                        self.raw_input.remove(sep_idx);
                    }
                    (Some(_), _) => {
                        self.pinned.pop();
                    }
                    (None, Some(sep_idx)) => {
                        self.raw_input.remove(sep_idx);
                    }
                    (None, None) => {
                        if self.raw_input.pop().is_some() {
                            self.pinned.retain(|p| p.raw_end <= self.raw_input.len());
                        } else {
                            if self.privacy == SessionPrivacy::Normal {
                                self.user_lm.undo(now_ms(), self.cfg.undo_window_ms);
                            }
                            if let Some(deleted) = self.left_context.pop() {
                                self.set_context_after_delete(deleted);
                            }
                        }
                    }
                }
            }
            Clear => self.clear(),
            SelectCandidate { index } => {
                committed = self.select(index);
                allow_nwp = committed.is_some() && self.raw_input.is_empty();
            }
            DemoteCandidate { index } => {
                if self.privacy == SessionPrivacy::Normal
                    && let Some(c) = self.last_snapshot.candidates.get(index)
                {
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
                    self.pinned.sort_by_key(|p| p.raw_start);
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
            RequestIdlePrediction => {
                if self.raw_input.is_empty() {
                    allow_nwp = true;
                    force_idle_predict = true;
                }
            }
            Space if self.mode == InputMode::English && !self.raw_input.is_empty() => {
                let mut word = self.select(0).unwrap_or_else(|| {
                    let raw = std::mem::take(&mut self.raw_input);
                    self.commit(&raw, false);
                    raw
                });
                // The editor replaces the composing span in one operation. Keep
                // the separator out of both the learned word and word history.
                word.push(' ');
                if self.privacy == SessionPrivacy::Normal {
                    self.left_context.push(' ');
                    self.user_lm.check_context(&self.left_context);
                }
                committed = Some(word);
            }
            Space if !self.raw_input.is_empty() && !self.last_snapshot.candidates.is_empty() => {
                committed = self.select(0);
                allow_nwp = committed.is_some() && self.raw_input.is_empty();
            }
            Space | Enter if !self.raw_input.is_empty() && self.mode == InputMode::PinyinT9 => {
                // Commercial T9 invariant: Space/Enter while composing commits composed
                // Chinese text (or pinned letters), never raw keypad digits like "64426".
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
        self.fast_with_idle_mode(committed, allow_nwp, force_idle_predict, start)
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
                let fallback = self.resolve_preedit(&[], "");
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

    fn set_context_after_delete(&mut self, deleted: char) {
        if let Some(word) = self.history.last_mut()
            && word.ends_with(deleted)
        {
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
                if let Some(layout) = &self.shuangpin {
                    return layout.decode(lex, raw, &self.pinned, &self.cfg, self.single_batch);
                }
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
        if self.privacy == SessionPrivacy::Normal {
            self.user_lm
                .preferences(&mut candidates, words.last().copied(), now);
        }
        // Prefix scores omit the cost of the remaining input. Never compare
        // them directly to complete paths, especially for long sentences.
        let full = candidates.partition_point(|c| c.consumed_len == self.raw_input.len());
        let mut ctx = RankContext {
            context_words: &words,
            static_lm: (!words.is_empty())
                .then_some(self.static_lm.as_deref())
                .flatten(),
            now_ms: now,
            ai_scores: scores,
            has_full_parse: candidates[..full].iter().any(|c| !c.is_abbreviation),
            is_short_t9: self.mode == InputMode::PinyinT9
                && self.raw_input.len() <= self.cfg.t9_abbrev_max_len,
            ..Default::default()
        };
        let ranker = CandidateRanker::default();
        ranker.rank(&mut candidates[..full], &ctx);
        if self.mode != InputMode::English
            && let Some(i) = candidates[..full]
                .iter()
                .position(|c| c.source == CandidateSource::UserPinned)
        {
            candidates[..=i].rotate_right(1);
        }
        ctx.ai_scores = scores.get(full..).unwrap_or_default();
        ranker.rank(&mut candidates[full..], &ctx);

        if self.page_prefix > 0 {
            let prefix = &self.last_snapshot.candidates[..self.page_prefix];
            let shown: HashSet<_> = prefix.iter().map(|c| c.id).collect();
            candidates.retain(|c| !shown.contains(&c.id));
            candidates.splice(..0, prefix.iter().cloned());
        }
        let (mut shown, more) = apply_batching(&candidates, &self.cfg, self.single_batch + 1);
        if self.cfg.enable_emoji_candidates
            && matches!(self.mode, InputMode::PinyinQwerty | InputMode::PinyinT9)
            && !self.raw_input.is_empty()
            && self.page_prefix == 0
        {
            shown = self.inject_emoji_candidates(shown);
        }
        (shown, more)
    }

    fn inject_emoji_candidates(&self, candidates: Vec<Candidate>) -> Vec<Candidate> {
        let total = candidates.len();
        let mut out = Vec::with_capacity(total + 10);
        let mut seen_emojis: HashSet<String> = candidates
            .iter()
            .filter(|c| c.kind == CandidateKind::Emoji)
            .map(|c| c.text.clone())
            .collect();
        let mut injected = 0usize;
        let mut next_id = candidates
            .iter()
            .map(|c| c.id)
            .max()
            .unwrap_or(0)
            .saturating_add(10_000);
        // Defer a single-char head candidate's emoji by one slot so the runner-up
        // homophone keeps slot #2 while the emoji stays immediately visible at #3.
        let mut deferred_head: Vec<Candidate> = Vec::new();
        for (idx, c) in candidates.into_iter().enumerate() {
            let max_for_word = if idx == 0 && c.text.chars().count() >= 2 {
                2
            } else {
                1
            };
            let matched: Vec<String> = if idx < 32
                && injected < 10
                && c.kind != CandidateKind::Emoji
                && c.user_preference >= 0.0
            {
                self.emoji_map
                    .lookup(&c.text)
                    .map(|list| {
                        list.iter()
                            .filter(|e| !seen_emojis.contains(*e))
                            .take(max_for_word.min(10 - injected))
                            .cloned()
                            .collect()
                    })
                    .unwrap_or_default()
            } else {
                Vec::new()
            };
            let is_single_head = idx == 0 && c.text.chars().count() == 1 && total > 1;
            let consumed = c.consumed_len;
            let syllables = c.syllable_count;
            let score = c.score - 0.05;
            let pinyin = c.pinyin.clone();
            out.push(c);
            for emoji in matched {
                seen_emojis.insert(emoji.clone());
                let cand = Candidate {
                    id: next_id,
                    text: emoji,
                    comment: None,
                    pinyin: pinyin.clone(),
                    consumed_len: consumed,
                    syllable_count: syllables,
                    score,
                    kind: CandidateKind::Emoji,
                    source: CandidateSource::PhraseIndex,
                    is_abbreviation: false,
                    is_pinned_emoji: false,
                    user_preference: 0.0,
                };
                next_id += 1;
                injected += 1;
                if is_single_head {
                    deferred_head.push(cand);
                } else {
                    out.push(cand);
                }
            }
            if idx == 1 && !deferred_head.is_empty() {
                out.append(&mut deferred_head);
            }
        }
        if !deferred_head.is_empty() {
            out.append(&mut deferred_head);
        }
        out
    }

    fn fast(
        &mut self,
        committed: Option<String>,
        allow_nwp: bool,
        start: Instant,
    ) -> EngineSnapshot {
        self.fast_with_idle_mode(committed, allow_nwp, false, start)
    }

    fn fast_with_idle_mode(
        &mut self,
        committed: Option<String>,
        allow_nwp: bool,
        force_idle_predict: bool,
        start: Instant,
    ) -> EngineSnapshot {
        self.revision = Default::default();
        self.sync_loaded_ai();
        if matches!(self.mode, InputMode::RimeNative { .. }) {
            return self.native_snapshot(None, committed, start);
        }
        let mut decoded = self.decode();
        self.merge_personal(&mut decoded.candidates);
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
        if self.privacy == SessionPrivacy::Normal
            && self.cfg.npu_enabled
            && let Some(ai) = &self.ai
        {
            if !self.last_fast_candidates.is_empty()
                && self.pinned.is_empty()
                && self.page_prefix == 0
            {
                ai.submit(AiTask {
                    generation: self.generation,
                    context: self.left_context.clone(),
                    candidates: self
                        .last_fast_candidates
                        .iter()
                        .map(|c| c.text.clone())
                        .collect(),
                    mode: AiTaskMode::Rescore,
                });
            } else if self.can_predict_next_word(allow_nwp) {
                let mode = if !force_idle_predict && self.cfg.defer_idle_prediction {
                    AiTaskMode::WarmupOnly
                } else {
                    AiTaskMode::IdlePredict
                };
                ai.submit(AiTask {
                    generation: self.generation,
                    context: self.left_context.clone(),
                    candidates: Vec::new(),
                    mode,
                });
            }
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
        self.sync_loaded_ai();
        let result = self.ai.as_ref()?.try_recv()?;
        if self.privacy != SessionPrivacy::Normal
            || result.generation != self.generation
            || !self.cfg.npu_enabled
            || !self.pinned.is_empty()
            || self.page_prefix > 0
        {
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
