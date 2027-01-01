//! Joint syllable and word lattice with bounded N-best search.
mod correction;
mod english;
pub mod lattice;
mod mixed;
mod shuangpin;

use boxime_core::{Candidate, CandidateKind, CandidateSource, PossibleSyllable};
use rustc_hash::FxHasher;
use std::hash::{Hash, Hasher};

pub use english::decode_english;
pub use lattice::{decode_qwerty, decode_t9};
pub use shuangpin::{Shuangpin, decode_shuangpin};

#[derive(Default, Debug)]
pub struct DecodeResult {
    pub candidates: Vec<Candidate>,
    pub possible_syllables: Vec<PossibleSyllable>,
    pub has_more_singles: bool,
    pub preedit: String,
}

impl std::ops::Deref for DecodeResult {
    type Target = [Candidate];
    fn deref(&self) -> &[Candidate] {
        &self.candidates
    }
}

fn candidate(
    text: String,
    consumed_len: usize,
    syllable_count: usize,
    score: f32,
    kind: CandidateKind,
    source: CandidateSource,
    is_abbreviation: bool,
) -> Candidate {
    candidate_with_pinyin(
        text,
        None,
        consumed_len,
        syllable_count,
        score,
        kind,
        source,
        is_abbreviation,
    )
}

#[allow(clippy::too_many_arguments)]
fn candidate_with_pinyin(
    text: String,
    pinyin: Option<String>,
    consumed_len: usize,
    syllable_count: usize,
    score: f32,
    kind: CandidateKind,
    source: CandidateSource,
    is_abbreviation: bool,
) -> Candidate {
    candidate_with_readings(
        text,
        pinyin,
        None,
        consumed_len,
        syllable_count,
        score,
        kind,
        source,
        is_abbreviation,
    )
}

#[allow(clippy::too_many_arguments)]
fn candidate_with_readings(
    text: String,
    pinyin: Option<String>,
    comment: Option<String>,
    consumed_len: usize,
    syllable_count: usize,
    score: f32,
    kind: CandidateKind,
    source: CandidateSource,
    is_abbreviation: bool,
) -> Candidate {
    let mut hash = FxHasher::default();
    (&text, consumed_len, kind).hash(&mut hash);
    Candidate {
        id: hash.finish(),
        text,
        comment,
        pinyin,
        consumed_len,
        syllable_count,
        score,
        kind,
        source,
        is_abbreviation,
        is_pinned_emoji: false,
        user_preference: 0.0,
    }
}

// Smoothed log probabilities are nonpositive, so adding a word cannot
// improve a path just by contributing another positive log count.
fn log_freq(weight: f32) -> f32 {
    0.45 * ((weight + 1.0) / 10_000_000.0).ln().min(0.0)
}
