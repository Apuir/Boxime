//! Only enable local replacement for a proven one-character-per-syllable alignment.
use super::*;
use boxime_lexicon::syllable_id;

#[derive(Default)]
pub(super) struct Revision {
    head: Option<Candidate>,
    history: Vec<Candidate>,
    options: Vec<Candidate>,
}

impl BoximeEngine {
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
                    && let Some(lex) = &self.lexicon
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
                    if *index < parts.len() && parts.len() + 1 == offsets.len() {
                        let mut seen = HashSet::new();
                        for len in [2, 1, 3] {
                            if parts.len() < len {
                                continue;
                            }
                            let begin = (*index).min(parts.len() - len);
                            let end = begin + len;
                            let Some(ids) = parts[begin..end]
                                .iter()
                                .map(|s| syllable_id(s))
                                .collect::<Option<Vec<_>>>()
                            else {
                                continue;
                            };
                            for entry in
                                lex.lookup_exact_syllables(&ids, if len == 1 { 32 } else { 16 })
                            {
                                let text = lex.text(entry);
                                if text.chars().count() != len
                                    || !text.chars().all(is_cjk_ideograph)
                                {
                                    continue;
                                }
                                let mut option = head.clone();
                                option
                                    .text
                                    .replace_range(offsets[begin]..offsets[end], text);
                                if option.text == head.text || !seen.insert(option.text.clone()) {
                                    continue;
                                }
                                option.id = self.revision.options.len() as u64;
                                option.source = CandidateSource::Revision;
                                option.comment = Some(text.to_owned());
                                self.revision.options.push(option);
                            }
                        }
                        if !self.revision.options.is_empty() {
                            self.revision.head = Some(head.clone());
                        }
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
