use super::*;
use boxime_lexicon::pinyin::syllable_to_t9;
use boxime_ranker::user_lm::words::{PersonalWord, WordCommand, WordData};
use std::collections::HashMap;

#[derive(Default)]
pub(super) struct PersonalIndex {
    by_code: HashMap<String, Vec<Arc<PersonalWord>>>,
    pub(super) partial: Option<(String, String)>,
}

impl PersonalIndex {
    pub(super) fn build(entries: &[PersonalWord]) -> Self {
        let mut index = Self::default();
        for entry in entries {
            index.insert(entry.clone());
        }
        index
    }

    fn insert(&mut self, word: PersonalWord) {
        let full = word.code.replace('\'', "");
        let initials = if word.short.is_empty() && word.code.contains('\'') {
            word.code
                .split('\'')
                .filter_map(|s| s.chars().next())
                .collect()
        } else {
            word.short.clone()
        };
        let word = Arc::new(word);
        for key in [full, initials] {
            if key.is_empty() {
                continue;
            }
            let mut keys = vec![key.clone()];
            if key.bytes().all(|b| b.is_ascii_alphabetic()) {
                keys.push(syllable_to_t9(&key));
            }
            for k in keys {
                let matches = self.by_code.entry(k).or_default();
                if matches.len() < 32 && !matches.iter().any(|w| w.word == word.word) {
                    matches.push(word.clone());
                }
            }
        }
    }
}

impl BoximeEngine {
    pub fn manage_words(&mut self, command: WordCommand) -> BoximeResult<WordData> {
        let readonly = matches!(command, WordCommand::List);
        let data = self.user_lm.manage(command)?;
        if !readonly {
            self.personal = PersonalIndex::build(&data.entries);
            self.advance();
            self.fast(None, false, Instant::now());
        }
        Ok(data)
    }

    pub(super) fn merge_personal(&self, candidates: &mut Vec<Candidate>) {
        if self.privacy != SessionPrivacy::Normal
            || self.raw_input.is_empty()
            || !self.pinned.is_empty()
            || self.personal.by_code.is_empty()
        {
            return;
        }
        let key = self.raw_input.to_ascii_lowercase().replace('\'', "");
        let Some(entries) = self.personal.by_code.get(&key) else {
            return;
        };
        let baseline = candidates.first().map_or(0., |c| c.score);
        let mut id = candidates
            .iter()
            .map(|c| c.id)
            .max()
            .unwrap_or_default()
            .saturating_add(1);
        for entry in entries.iter().rev() {
            if !self.cfg.enable_abbreviation
                && entry.code.replace('\'', "") != key
                && syllable_to_t9(&entry.code) != key
            {
                continue;
            }
            let raw = self.mode == InputMode::English;
            if raw && !entry.word.is_ascii() {
                continue;
            }
            if raw && entry.word == self.raw_input {
                continue;
            }
            let score = baseline
                + entry.weight as f32
                + if entry.pinned {
                    20.
                } else if entry.automatic {
                    -0.5
                } else {
                    0.5
                };
            candidates.retain(|c| c.text != entry.word);
            let index = if raw || !entry.pinned && (entry.weight < 0 || entry.automatic) {
                usize::from(
                    candidates
                        .first()
                        .is_some_and(|c| c.consumed_len == self.raw_input.len()),
                )
            } else {
                0
            };
            candidates.insert(
                index,
                Candidate {
                    id,
                    text: entry.word.clone(),
                    comment: Some(
                        if entry.pinned {
                            "已固定"
                        } else {
                            "个人词库"
                        }
                        .into(),
                    ),
                    pinyin: Some(entry.code.clone()),
                    consumed_len: self.raw_input.len(),
                    syllable_count: entry.code.split('\'').count(),
                    score,
                    kind: CandidateKind::Phrase,
                    source: if entry.pinned {
                        CandidateSource::UserPinned
                    } else {
                        CandidateSource::UserLm
                    },
                    is_abbreviation: false,
                    is_pinned_emoji: false,
                    user_preference: 0.,
                },
            );
            id = id.saturating_add(1);
        }
    }

    pub(super) fn collect_segment(&mut self, text: &str, reading: Option<String>) {
        if self.privacy != SessionPrivacy::Normal
            || !matches!(self.mode, InputMode::PinyinQwerty | InputMode::PinyinT9)
            || !text.chars().all(is_cjk_ideograph)
        {
            self.personal.partial = None;
            return;
        }
        let Some(code) = reading.filter(|s| {
            !s.is_empty()
                && s.split('\'').count() == text.chars().count()
                && s.split('\'')
                    .all(|p| boxime_lexicon::syllable_id(p).is_some())
        }) else {
            self.personal.partial = None;
            return;
        };
        let previous = self.personal.partial.take();
        let compound = previous.is_some();
        let (mut word, mut py) = previous.unwrap_or_default();
        word.push_str(text);
        if !py.is_empty() {
            py.push('\'');
        }
        py.push_str(&code);
        if word.chars().count() > 12 {
            return;
        }
        if !self.raw_input.is_empty() {
            self.personal.partial = Some((word, py));
        } else if compound {
            let entry = PersonalWord {
                word,
                code: py,
                short: String::new(),
                pinned: false,
                weight: 0,
                automatic: true,
            };
            if self.user_lm.learn_compound(entry.clone()).is_ok() {
                self.personal.insert(entry);
            }
        }
    }
}
