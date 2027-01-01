//! The spelling rules follow Wanxiang's two-key Pinyin layouts. Build the
//! reverse map once, then reuse the ordinary lattice via fixed raw spans.
use crate::{DecodeResult, decode_qwerty};
use boxime_core::{EngineConfig, PinnedSyllable};
use boxime_lexicon::{Lexicon, SyllableId, pinyin::SYLLABLES, syllable_id};
use std::{borrow::Cow, sync::LazyLock};

type Table = [Option<SyllableId>; 26 * 27];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Layout {
    Flypy,
    Zrm,
    Microsoft,
    Sogou,
}

fn index(code: &[u8]) -> Option<usize> {
    let [a @ b'a'..=b'z', b] = *code else {
        return None;
    };
    let col = match b {
        b';' => 26,
        b'a'..=b'z' => b - b'a',
        _ => return None,
    };
    Some(usize::from(a - b'a') * 27 + usize::from(col))
}

impl Layout {
    fn code(self, syllable: &str) -> Option<[u8; 2]> {
        let key = |flypy, standard| if self == Self::Flypy { flypy } else { standard };
        let zero_o = matches!(self, Self::Microsoft | Self::Sogou);
        let first = syllable.as_bytes()[0];
        let (initial, tail) = match first {
            b'a' | b'e' | b'o' if zero_o => (b'o', syllable),
            b'a' | b'e' | b'o' if syllable.len() == 2 => {
                return Some([first, syllable.as_bytes()[1]]);
            }
            b'a' | b'e' | b'o' => (first, syllable),
            _ if syllable.starts_with("zh") => (b'v', &syllable[2..]),
            _ if syllable.starts_with("ch") => (b'i', &syllable[2..]),
            _ if syllable.starts_with("sh") => (b'u', &syllable[2..]),
            _ => (first, &syllable[1..]),
        };
        let last = match tail {
            "iu" => b'q',
            "uan" | "van" | "er" => b'r',
            "ue" | "ve" => b't',
            "uo" => b'o',
            "ong" | "iong" => b's',
            "en" => b'f',
            "eng" => b'g',
            "ang" => b'h',
            "an" => b'j',
            "ian" => b'm',
            "ui" => b'v',
            "ing" if zero_o => b';',
            "v" if zero_o => b'y',
            "ing" | "uai" => key(b'k', b'y'),
            "ia" | "ua" => key(b'x', b'w'),
            "un" | "vn" => key(b'y', b'p'),
            "iang" | "uang" => key(b'l', b'd'),
            "iao" => key(b'n', b'c'),
            "ao" => key(b'c', b'k'),
            "ai" => key(b'd', b'l'),
            "ei" => key(b'w', b'z'),
            "ie" => key(b'p', b'x'),
            "ou" => key(b'z', b'b'),
            "in" => key(b'b', b'n'),
            _ if tail.len() == 1 => tail.as_bytes()[0],
            _ => return None,
        };
        Some([initial, last])
    }

    fn build(self) -> Table {
        let mut table = [None; 26 * 27];
        for (i, &syllable) in SYLLABLES.iter().enumerate() {
            let Some(code) = self.code(syllable) else {
                continue;
            };
            // 'lo' and 'luo' collide. Prefer the productive -uo final.
            table[index(&code).unwrap()] = Some(i as SyllableId);
            if matches!(syllable, "ju" | "qu" | "xu" | "yu") {
                let alias = if matches!(self, Self::Sogou | Self::Microsoft) {
                    b'y'
                } else {
                    b'v'
                };
                table[index(&[code[0], alias]).unwrap()] = Some(i as SyllableId);
            }
            if self == Self::Microsoft && code[1] == b't' {
                table[index(&[code[0], b'v']).unwrap()] = Some(i as SyllableId);
            }
        }
        table
    }
}

fn table(name: &str) -> Option<&'static Table> {
    static FLY: LazyLock<Table> = LazyLock::new(|| Layout::Flypy.build());
    static ZRM: LazyLock<Table> = LazyLock::new(|| Layout::Zrm.build());
    static MS: LazyLock<Table> = LazyLock::new(|| Layout::Microsoft.build());
    static SOGOU: LazyLock<Table> = LazyLock::new(|| Layout::Sogou.build());
    match name {
        "flypy" => Some(&FLY),
        "zrm" => Some(&ZRM),
        "mspy" => Some(&MS),
        "sogou" => Some(&SOGOU),
        _ => None,
    }
}

/// Compiled at configuration time. Unmodified layouts share a static table.
pub struct Shuangpin(Cow<'static, Table>);

impl Shuangpin {
    /// A preset accepts optional literal pair overrides, e.g. `flypy:xx=han,mp=yue`.
    pub fn parse(scheme: &str) -> Option<Self> {
        if scheme.len() > 8192 {
            return None;
        }
        let mut parts = scheme.split(':');
        let mut codes = Cow::Borrowed(table(parts.next()?)?);
        if let Some(overrides) = parts.next() {
            let mut seen = [false; 26 * 27];
            for rule in overrides.split(',') {
                let (key, reading) = rule.split_once('=')?;
                let idx = index(key.as_bytes())?;
                if seen[idx] {
                    return None;
                }
                seen[idx] = true;
                codes.to_mut()[idx] = Some(syllable_id(reading)?);
            }
        }
        parts.next().is_none().then_some(Self(codes))
    }

    pub fn decode(
        &self,
        lex: &Lexicon,
        raw: &str,
        pins: &[PinnedSyllable],
        cfg: &EngineConfig,
        batch: usize,
    ) -> DecodeResult {
        let fallback = || decode_qwerty(lex, raw, pins, cfg, batch);
        if !raw.is_ascii() || !pins.is_empty() {
            return fallback();
        }
        let codes = &self.0;
        let mut input = raw.as_bytes().to_owned();
        let mut fixed = Vec::with_capacity(raw.len().div_ceil(2));
        let mut i = 0;
        while i < input.len() {
            if input[i] == b'\'' {
                i += 1;
                continue;
            }
            if !input[i].is_ascii_lowercase() {
                break;
            }
            if i + 1 == input.len() || input[i + 1] == b'\'' {
                let initial = match input[i] {
                    b'u' => 's',
                    b'i' => 'c',
                    b'v' => 'z',
                    c => c as char,
                };
                fixed.push(PinnedSyllable {
                    raw_start: i,
                    raw_end: i + 1,
                    syllable: initial.to_string(),
                });
                i += 1;
                continue;
            }
            let Some(id) = index(&input[i..i + 2]).and_then(|at| codes[at]) else {
                break;
            };
            fixed.push(PinnedSyllable {
                raw_start: i,
                raw_end: i + 2,
                syllable: SYLLABLES[id as usize].to_owned(),
            });
            if input[i + 1] == b';' {
                // The locked edge supplies the only reading. Keep exactly one
                // ASCII byte here to preserve offsets through the Qwerty parser.
                input[i + 1] = b'i';
            }
            i += 2;
        }
        if fixed.is_empty() {
            return fallback();
        }
        let mut result = decode_qwerty(
            lex,
            std::str::from_utf8(&input).unwrap(),
            &fixed,
            cfg,
            batch,
        );
        if result.candidates.is_empty() {
            result.preedit = raw.to_owned();
        }
        result
    }
}

/// Invalid settings fall back to ordinary Qwerty without losing any keys.
pub fn decode_shuangpin(
    lex: &Lexicon,
    raw: &str,
    pins: &[PinnedSyllable],
    cfg: &EngineConfig,
    batch: usize,
    scheme: &str,
) -> DecodeResult {
    match Shuangpin::parse(scheme) {
        Some(layout) => layout.decode(lex, raw, pins, cfg, batch),
        None => decode_qwerty(lex, raw, pins, cfg, batch),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use boxime_lexicon::LexiconBuilder;

    fn lexicon() -> Lexicon {
        let mut b = LexiconBuilder::new();
        for (word, py) in [
            ("你", "ni"),
            ("好", "hao"),
            ("你好", "ni hao"),
            ("北京", "bei jing"),
            ("中国", "zhong guo"),
            ("爱", "ai"),
            ("你好中国", "ni hao zhong guo"),
            ("汉语", "han yu"),
            ("汉月", "han yue"),
            ("啊", "a"),
        ] {
            b.add_pinyin(word, py, 1000.).unwrap();
        }
        Lexicon::from_bytes(b.build().unwrap()).unwrap()
    }

    #[test]
    fn custom_rules_are_validated_before_activation() {
        for invalid in [
            "unknown",
            "zrm:",
            "flypy:xx=abc",
            "flypy:yy=hao,yy=ni",
            "mspy:ii=ni:jj=hao",
            "sogou:ii=ni,",
            "zrm:i=hao",
            "flypy:错=ni",
        ] {
            assert!(Shuangpin::parse(invalid).is_none(), "{invalid}");
        }
        assert!(Shuangpin::parse("sogou:j;=jing").is_some());
    }

    #[test]
    fn presets_expand_initials_finals_and_zero_initials() {
        let lex = lexicon();
        for (preset, code, word, py) in [
            ("flypy", "nihc", "你好", "ni'hao"),
            ("zrm", "nihk", "你好", "ni'hao"),
            ("flypy", "bwjk", "北京", "bei'jing"),
            ("zrm", "bzjy", "北京", "bei'jing"),
            ("mspy", "bzj;", "北京", "bei'jing"),
            ("sogou", "bzj;", "北京", "bei'jing"),
            ("zrm", "ai", "爱", "ai"),
            ("mspy", "ol", "爱", "ai"),
            ("sogou", "oa", "啊", "a"),
            ("flypy", "aa", "啊", "a"),
            ("flypy", "vsgo", "中国", "zhong'guo"),
            ("mspy", "hjyv", "汉月", "han'yue"),
            ("sogou", "hjyy", "汉语", "han'yu"),
            ("flypy:xx=han,mp=yue", "xxmp", "汉月", "han'yue"),
        ] {
            let out = decode_shuangpin(&lex, code, &[], &Default::default(), 0, preset);
            assert_eq!(out[0].text, word, "{code}");
            assert_eq!(out[0].consumed_len, code.len());
            assert_eq!(out[0].pinyin.as_deref(), Some(py));
        }
    }

    #[test]
    fn prefix_and_single_character_consumption_stay_in_key_coordinates() {
        let lex = lexicon();
        for code in ["nihcvsgo", "ni'hcvsgo"] {
            let out = decode_shuangpin(&lex, code, &[], &Default::default(), 0, "flypy");
            let len = |word: &str| out.iter().find(|c| c.text == word).unwrap().consumed_len;
            assert_eq!(len("你好中国"), code.len());
            assert_eq!(&code[len("你好")..], "vsgo");
            assert_eq!(&code[len("你")..], "hcvsgo");
        }
        let out = decode_shuangpin(&lex, "nih", &[], &Default::default(), 0, "flypy");
        assert!(out.iter().any(|c| c.text == "你好" && c.consumed_len == 3));
        let out = decode_shuangpin(&lex, "nihao", &[], &Default::default(), 0, "flypy:bad");
        assert_eq!(out[0].text, "你好");
    }
}
