//! Only enable local replacement for a proven one-character-per-syllable alignment.
use super::*;
use boxime_lexicon::syllable_id;

#[derive(Default)]
pub(super) struct Revision {
    head: Option<Candidate>,
    history: Vec<Candidate>,
    options: Vec<Candidate>,
}

pub(super) struct RecentCommit {
    generation: u64,
    at: Instant,
    raw: String,
    selected: Candidate,
    originals: Vec<Candidate>,
}

#[derive(Serialize)]
pub struct ReplacementList {
    pub text: String,
    pub raw: String,
    pub pinyin: Option<String>,
    pub options: Vec<String>,
}

impl BoximeEngine {
    fn local_options(&self, head: &Candidate, index: usize) -> Vec<Candidate> {
        let mut options = Vec::new();
        if let Some(lex) = &self.lexicon
            && let Some(py) = &head.pinyin
            && head.text.chars().all(is_cjk_ideograph)
        {
            let parts: Vec<_> = py.split('\'').collect();
            let offsets: Vec<_> = head
                .text
                .char_indices()
                .map(|(i, _)| i)
                .chain(std::iter::once(head.text.len()))
                .collect();
            if index < parts.len() && parts.len() + 1 == offsets.len() {
                let mut seen = HashSet::new();
                for len in [2, 1, 3] {
                    if parts.len() < len {
                        continue;
                    }
                    let begin = (index).min(parts.len() - len);
                    let end = begin + len;
                    let Some(ids) = parts[begin..end]
                        .iter()
                        .map(|s| syllable_id(s))
                        .collect::<Option<Vec<_>>>()
                    else {
                        continue;
                    };
                    for entry in lex.lookup_exact_syllables(&ids, if len == 1 { 32 } else { 16 }) {
                        let text = lex.text(entry);
                        if text.chars().count() != len || !text.chars().all(is_cjk_ideograph) {
                            continue;
                        }
                        let mut option = head.clone();
                        option
                            .text
                            .replace_range(offsets[begin]..offsets[end], text);
                        if option.text == head.text || !seen.insert(option.text.clone()) {
                            continue;
                        }
                        option.id = options.len() as u64;
                        option.source = CandidateSource::Revision;
                        option.comment = Some(text.to_owned());
                        options.push(option);
                    }
                }
            }
        }
        options
    }

    pub(super) fn remember_selection(&mut self, index: usize) {
        let head = &self.last_snapshot.candidates[index];
        if self.privacy != SessionPrivacy::Normal
            || !matches!(self.mode, InputMode::PinyinQwerty | InputMode::PinyinT9)
            || self.raw_input.is_empty()
            || self.raw_input.len() > 128
            || head.consumed_len != self.raw_input.len()
            || head.pinyin.is_none()
            || head.text.chars().count() > 32
            || !head.text.chars().all(is_cjk_ideograph)
        {
            return;
        }
        self.recent_commit = Some(RecentCommit {
            generation: self.generation.0,
            at: Instant::now(),
            raw: self.raw_input.clone(),
            selected: head.clone(),
            originals: self
                .last_snapshot
                .candidates
                .iter()
                .filter(|c| {
                    c.consumed_len == self.raw_input.len()
                        && c.text != head.text
                        && c.text.chars().all(is_cjk_ideograph)
                })
                .take(32)
                .cloned()
                .collect(),
        });
    }

    // Querying replacements never changes composition, ranking or the editor.
    pub fn replacements(&self, generation: u64, index: Option<usize>) -> Option<ReplacementList> {
        let recent = self.recent_commit.as_ref()?;
        if self.privacy != SessionPrivacy::Normal
            || generation != recent.generation
            || !self.raw_input.is_empty()
            || recent.at.elapsed() > Duration::from_secs(30)
        {
            return None;
        }
        let head = &recent.selected;
        let options = match index {
            Some(i) => self
                .local_options(head, i)
                .into_iter()
                .map(|c| c.text)
                .collect(),
            None => recent.originals.iter().map(|c| c.text.clone()).collect(),
        };
        Some(ReplacementList {
            text: head.text.clone(),
            raw: recent.raw.clone(),
            pinyin: head.pinyin.clone(),
            options,
        })
    }

    pub fn finish_replacement(
        &mut self,
        generation: u64,
        index: Option<usize>,
        text: &str,
    ) -> bool {
        let Some(list) = self.replacements(generation, index) else {
            return false;
        };
        if !list.options.iter().any(|s| s == text) {
            return false;
        }
        self.recent_commit = None;
        self.advance();
        if let Some(prefix) = self.left_context.strip_suffix(&list.text) {
            let prefix = prefix.to_string();
            self.user_lm
                .undo_if_matches(&list.text, now_ms(), self.cfg.undo_window_ms);
            self.set_context(prefix);
            self.commit(text, true);
        }
        self.fast(None, false, Instant::now());
        true
    }

    pub(super) fn revision_event(
        &mut self,
        key: &KeyInput,
        start: Instant,
    ) -> Option<EngineSnapshot> {
        use KeyInput::*;
        match key {
            EditSyllable { index } => {
                self.revision.options.clear();
                if let Some(head) = self
                    .revision
                    .head
                    .as_ref()
                    .or_else(|| self.last_snapshot.candidates.first())
                    && head.consumed_len == self.raw_input.len()
                    && !self.raw_input.is_empty()
                {
                    self.revision.options = self.local_options(head, *index);
                    if !self.revision.options.is_empty() {
                        self.revision.head = Some(head.clone());
                    }
                }
            }
            SelectCandidate { index } if !self.revision.options.is_empty() => {
                if let Some(choice) = self.revision.options.get(*index).cloned() {
                    let previous = self.revision.head.replace(choice)?;
                    self.revision.history.push(previous);
                    if self.revision.history.len() > 16 {
                        self.revision.history.remove(0);
                    }
                    self.revision.options.clear();
                }
            }
            UndoRevision | Backspace if self.revision.head.is_some() => {
                if self.revision.options.is_empty() {
                    self.revision.head = self.revision.history.pop();
                } else {
                    self.revision.options.clear();
                }
                if self.revision.history.is_empty() {
                    self.revision = Revision::default();
                    return Some(self.fast(None, false, start));
                }
            }
            UndoRevision => {}
            Space | Enter if self.revision.head.is_some() => {
                // Confirm only the last explicit choice, never the first preview.
                let head = self.revision.head.take()?;
                self.last_snapshot.candidates = vec![head];
                self.revision = Revision::default();
                let committed = self.select(0);
                return Some(self.fast(committed, true, start));
            }
            _ => {
                self.revision = Revision::default();
                return None;
            }
        }
        let mut frame = self.last_snapshot.clone();
        frame.committed_text = None;
        frame.generation = self.generation;
        frame.latency_us = 0;
        frame.stage = FrameStage::FastFrame0;
        if let Some(head) = &self.revision.head {
            frame.backend_tag = if self.revision.options.is_empty() {
                "revised"
            } else {
                "revising"
            }
            .into();
            frame.has_more_singles = false;
            frame.possible_syllables.clear();
            frame.candidates = if self.revision.options.is_empty() {
                let mut corrected = head.clone();
                corrected.comment = None;
                vec![corrected]
            } else {
                self.revision.options.clone()
            };
        }
        Some(self.publish(frame, start))
    }
}
