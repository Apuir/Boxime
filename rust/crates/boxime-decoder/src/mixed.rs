//! Literal edges share a beam with Pinyin. Every edge consumes an exact code.
use boxime_core::PinnedSyllable;
use boxime_lexicon::{Lexicon, syllable_id};

pub(crate) fn is_symbol(b: u8) -> bool {
    b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.' | b'_' | b'#')
}

pub(crate) fn visit<'a>(
    lex: &'a Lexicon,
    raw: &'a str,
    pins: &[PinnedSyllable],
    start: usize,
    mut emit: impl FnMut(usize, &'a str, f32),
) {
    let tail = &raw[start..];
    let boundary = pins
        .iter()
        .filter(|p| p.raw_end > start)
        .map(|p| p.raw_start.saturating_sub(start))
        .min()
        .unwrap_or(tail.len());
    let span = tail[..boundary].split('\'').next().unwrap_or_default();
    if span.is_empty() {
        return;
    }
    let end = |len: usize| start + len + tail[len..].bytes().take_while(|&b| b == b'\'').count();
    let numeric = span.bytes().take_while(u8::is_ascii_digit).count();
    if numeric > 0 {
        emit(end(numeric), &span[..numeric], -1.0);
    }
    for entry in lex.lookup_english_prefix(span, 4) {
        let word = lex.text(entry);
        if span.len() >= 3 && word.eq_ignore_ascii_case(span) && syllable_id(span).is_none() {
            emit(end(span.len()), word, -3.0);
        }
    }
}
