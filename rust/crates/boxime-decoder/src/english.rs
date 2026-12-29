use crate::{DecodeResult, candidate, log_freq};
use boxime_core::{CandidateKind, CandidateSource, EngineConfig};
use boxime_lexicon::{Lexicon, pinyin::qwerty_adjacent_penalty};
use rustc_hash::FxHashMap;

pub fn decode_english(lex: &Lexicon, raw: &str, cfg: &EngineConfig) -> DecodeResult {
    let mut result = DecodeResult {
        preedit: raw.to_owned(),
        ..DecodeResult::default()
    };
    if cfg.english_raw_head {
        result.candidates.push(candidate(
            raw.to_owned(),
            raw.len(),
            0,
            0.0,
            CandidateKind::Raw,
            CandidateSource::LatticeDecoder,
            false,
        ));
    }
    if raw.is_empty() {
        return result;
    }
    let upper =
        raw.bytes().all(|c| !c.is_ascii_lowercase()) && raw.bytes().any(|c| c.is_ascii_uppercase());
    let title = raw.as_bytes()[0].is_ascii_uppercase();
    let mut best = FxHashMap::default();
    let mut gather = |prefix: &str, cost: f32| {
        let cap = if cost == 0.0 { 256 } else { 12 };
        for entry in lex.lookup_english_prefix(prefix, cap) {
            let word = lex.text(entry);
            let mut text = if upper {
                word.to_ascii_uppercase()
            } else {
                word.to_ascii_lowercase()
            };
            if title && let Some(first) = text.get_mut(..1) {
                first.make_ascii_uppercase();
            }
            if cfg.english_raw_head && text == raw {
                continue;
            }
            let score = log_freq(entry.weight) + cost
                - 0.08 * word.len().saturating_sub(prefix.len()) as f32;
            let prev = best.entry(text).or_insert(f32::NEG_INFINITY);
            *prev = prev.max(score);
        }
    };
    let lower = raw.to_ascii_lowercase();
    gather(&lower, 0.0);
    if cfg.enable_typo_correction && lower.is_ascii() && (2..=48).contains(&lower.len()) {
        let mut key = lower.into_bytes();
        for i in 0..key.len() {
            let old = key[i];
            if i + 1 < key.len() && old != key[i + 1] {
                key.swap(i, i + 1);
                gather(std::str::from_utf8(&key).unwrap(), -1.6);
                key.swap(i, i + 1);
            }
            for c in b'a'..=b'z' {
                if let Some(cost) = qwerty_adjacent_penalty(old as char, c as char) {
                    key[i] = c;
                    gather(std::str::from_utf8(&key).unwrap(), cost);
                }
            }
            key[i] = old;
        }
    }
    let mut words: Vec<_> = best.into_iter().collect();
    words.sort_unstable_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    result
        .candidates
        .extend(
            words
                .into_iter()
                .take(cfg.primary_block_size)
                .map(|(text, score)| {
                    candidate(
                        text,
                        raw.len(),
                        0,
                        score,
                        CandidateKind::English,
                        CandidateSource::PhraseIndex,
                        false,
                    )
                }),
        );
    result
}
