//! Literal edges share a beam with Pinyin. Every edge consumes an exact code.
use boxime_core::PinnedSyllable;
use boxime_lexicon::{Lexicon, pinyin::MAX_SYLLABLE_LEN, syllable_id};

use boxime_lexicon::pack::MAX_LITERAL_CODE as MAX_CODE;
pub(crate) use boxime_lexicon::pack::literal_symbol as is_symbol;

// Proper nouns in an English dictionary often include romanized place names.
// Preserve their spelling as an alternative without replacing an exact Hanzi path.
fn pinyin_spelling(code: &str) -> bool {
    if !code.bytes().all(|b| b.is_ascii_lowercase()) {
        return false;
    }
    let mut reachable = [false; MAX_CODE + 1];
    reachable[0] = true;
    for i in 0..code.len() {
        if !reachable[i] {
            continue;
        }
        for j in i + 1..=code.len().min(i + MAX_SYLLABLE_LEN) {
            let syllable = &code[i..j];
            if !matches!(syllable, "m" | "n") && syllable_id(syllable).is_some() {
                reachable[j] = true;
            }
        }
    }
    reachable[code.len()]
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
    let span = tail[..boundary.min(MAX_CODE)]
        .split('\'')
        .next()
        .unwrap_or_default();
    if span.is_empty() {
        return;
    }
    let end = |len: usize| start + len + tail[len..].bytes().take_while(|&b| b == b'\'').count();

    // Preserve explicit acronyms and part numbers even with a user dictionary
    // that contains no English entries. A lowercase spelling can still be Pinyin.
    let upper = span.bytes().take_while(u8::is_ascii_uppercase).count();
    let letters = span.bytes().take_while(u8::is_ascii_alphabetic).count();
    let digits = span[letters..]
        .bytes()
        .take_while(u8::is_ascii_digit)
        .count();
    if digits > 0 && (letters == upper || (letters <= 4 && !pinyin_spelling(&span[..letters]))) {
        let len = letters + digits;
        let score = if letters == 0 || letters == upper {
            -1.0
        } else {
            -8.0
        };
        emit(end(len), &span[..len], score);
    } else if upper >= 2 {
        emit(end(upper), &span[..upper], -1.0);
    }

    lex.visit_english_codes(span, 6, |len, entries| {
        if len < 2 {
            return;
        }
        let code = &span[..len];
        let explicit_case = code.bytes().any(|b| b.is_ascii_uppercase());
        let exact_syllable = (!explicit_case).then(|| syllable_id(code)).flatten();
        let mut pinyin = None;
        for entry in entries {
            let word = lex.text(entry);
            if word.len() > MAX_CODE * 4 {
                continue;
            }
            let mixed = !word.is_ascii() && word.bytes().any(|b| b.is_ascii_alphanumeric());
            let acronym = word.bytes().any(|b| b.is_ascii_uppercase())
                && !word.bytes().any(|b| b.is_ascii_lowercase());
            let exact = word.eq_ignore_ascii_case(code);
            let compound = word.contains(' ')
                && word
                    .bytes()
                    .filter(|&b| b != b' ')
                    .map(|b| b.to_ascii_lowercase())
                    .eq(code.bytes().map(|b| b.to_ascii_lowercase()));
            if !(mixed || exact || compound) || (len == 2 && !(acronym || explicit_case || mixed)) {
                continue;
            }
            let text = if explicit_case && exact { code } else { word };
            let score = if explicit_case {
                -1.0
            } else if let Some(id) = exact_syllable {
                if acronym && entry.weight >= 100. && len == 2 {
                    lex.lookup_single_chars(id, 0, 1)
                        .first()
                        .map_or(-5., |head| crate::log_freq(head.weight) - 0.2)
                } else {
                    -7.
                }
            } else if !acronym && *pinyin.get_or_insert_with(|| pinyin_spelling(code)) {
                -7.
            } else if mixed {
                -1.0
            } else if !acronym
                && !mixed
                && entry.weight < 100.
                && len >= 3
                && (syllable_id(&code[..len - 1]).is_some() || syllable_id(&code[1..]).is_some())
            {
                // An infrequent English word can also be exact Pinyin followed
                // by a single initial (or vice versa). Keep both selectable.
                -9.
            } else if len == 2 {
                -5.0
            } else if acronym {
                -1.9
            } else {
                let case_bonus = if word.as_bytes()[0].is_ascii_uppercase() {
                    0.7
                } else {
                    0.
                };
                -3.0 + case_bonus + 0.1 * entry.weight.ln_1p().min(8.)
            };
            emit(end(len), text, score);
        }
    });
}
