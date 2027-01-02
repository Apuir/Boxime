//! Set BOXIME_TEST_LEXICON to replay the same events against a compiled dictionary.
use boxime_core::{
    CandidateSource, EngineConfig, InputMode,
    KeyInput::{self, *},
    SessionPrivacy,
};
use boxime_engine::BoximeEngine;
use boxime_lexicon::{LexiconBuilder, MmapLexicon};
use std::sync::Arc;

fn lexicon() -> Arc<MmapLexicon> {
    if let Some(path) = std::env::var_os("BOXIME_TEST_LEXICON") {
        return Arc::new(MmapLexicon::open(path).unwrap());
    }
    let mut builder = LexiconBuilder::new();
    for (word, code) in [
        ("你", "ni"),
        ("泥", "ni"),
        ("好", "hao"),
        ("号", "hao"),
        ("你好", "ni hao"),
        ("拟好", "ni hao"),
        ("我", "wo"),
        ("北京", "bei jing"),
        ("西安", "xi an"),
        ("先", "xian"),
    ] {
        builder.add_pinyin(word, code, 1000.).unwrap();
    }
    builder.add_english("Boxime", 1000.).unwrap();
    Arc::new(MmapLexicon::from_bytes(builder.build().unwrap()).unwrap())
}

fn mode(n: usize) -> InputMode {
    [
        InputMode::PinyinQwerty,
        InputMode::PinyinT9,
        InputMode::English,
    ][n % 3]
        .clone()
}

fn character(mode: &InputMode, byte: u8) -> KeyInput {
    if mode == &InputMode::PinyinT9 {
        T9Digit { digit: byte - b'0' }
    } else {
        Char { ch: byte as char }
    }
}

#[test]
fn seeded_key_sequences_preserve_editor_and_candidate_invariants() {
    let lex = lexicon();
    for seed in [0x1711_u64, 0xb07e, 0x4392, 0x97c0] {
        let mut state = seed;
        let mut cfg = EngineConfig {
            npu_enabled: false,
            ..Default::default()
        };
        let mut engine = BoximeEngine::new(cfg.clone(), Some(lex.clone()), None, None).unwrap();
        let mut privacy = SessionPrivacy::Normal;
        for step in 0..1024 {
            state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            let n = (state >> 32) as usize;
            let before = engine.snapshot().clone();
            let mut boundary = false;
            let mut selection = None;
            let mut appended = None;
            let frame = match step % 64 {
                0 => {
                    privacy = [
                        SessionPrivacy::Normal,
                        SessionPrivacy::Password,
                        SessionPrivacy::Private,
                    ][(step / 64) % 3];
                    boundary = true;
                    engine.handle_input(BeginSession { privacy })
                }
                1 => {
                    boundary = true;
                    cfg.shuangpin.clear();
                    engine.set_mode(mode(step / 192 + seed as usize))
                }
                // Force some valid multi-syllable compositions between arbitrary edits.
                2..=6 => {
                    let word = match before.mode {
                        InputMode::PinyinT9 => b"64426",
                        InputMode::PinyinQwerty => b"nihao",
                        _ => b"boxim",
                    };
                    engine.handle_input(character(&before.mode, word[step % 64 - 2]))
                }
                7 => engine.handle_input(EditSyllable { index: n % 2 }),
                8 => engine.handle_input(SelectCandidate { index: 0 }),
                9 => engine.handle_input(if n % 2 == 0 { UndoRevision } else { Space }),
                _ if n % 64 == 0 => {
                    boundary = true;
                    engine.set_mode(mode(n / 64))
                }
                _ if n % 64 == 1 => {
                    cfg.enable_typo_correction = n & 128 == 0;
                    cfg.shuangpin = ["", "flypy", "zrm", "mspy", "sogou"][(n / 256) % 5].into();
                    engine.update_config(cfg.clone()).unwrap()
                }
                _ => {
                    let i = n / 64;
                    let index = i % (before.candidates.len() + 1);
                    let key = match n % 64 {
                        2 => BeginSession { privacy },
                        3 => Clear,
                        4 => Enter,
                        5..=6 => Space,
                        7 => CommitPair {
                            open: "（".into(),
                            close: "）".into(),
                        },
                        8 => CommitText {
                            text: "👨‍👩‍👧".into()
                        },
                        9 => RequestIdlePrediction,
                        10 => SetContext {
                            left_context: "测试🙂".into(),
                        },
                        11 => LoadMoreSingles,
                        12 => DemoteCandidate { index },
                        13..=14 => EditSyllable { index: i % 5 },
                        15 => UndoRevision,
                        16..=18 => SelectPossibleSyllable {
                            index: i % (before.possible_syllables.len() + 1),
                        },
                        19..=21 => {
                            if before.backend_tag != "revising" {
                                selection = before.candidates.get(index);
                            }
                            SelectCandidate { index }
                        }
                        22..=26 => Backspace,
                        27..=28 => Segment,
                        _ => {
                            let alphabet: &[u8] = match before.mode {
                                InputMode::PinyinT9 => b"23456789",
                                InputMode::PinyinQwerty => b"abcdefghijklmnopqrstuvwxyz-32;",
                                _ => b"ABCDEFGHIjkhlmnopa012345",
                            };
                            let byte = alphabet[i % alphabet.len()];
                            appended = Some(byte as char);
                            character(&before.mode, byte)
                        }
                    };
                    boundary = matches!(key, BeginSession { .. } | Clear);
                    engine.handle_input(key)
                }
            };
            let at = format!("seed={seed:#x} step={step} state={state:#x}");
            let raw = &frame.raw_input;
            assert_eq!(frame.generation, before.generation.next(), "{at}");
            assert_eq!(frame.generation, engine.snapshot().generation, "{at}");
            if boundary || privacy == SessionPrivacy::Password {
                assert!(
                    raw.is_empty()
                        && frame.preedit.is_empty()
                        && frame.candidates.is_empty()
                        && frame.possible_syllables.is_empty()
                        && engine.pinned().is_empty(),
                    "{at}"
                );
                assert!(engine.snapshot().committed_text.is_none(), "{at}");
            } else if let Some(ch) = appended {
                assert_eq!(raw, &format!("{}{ch}", before.raw_input), "{at}");
            } else if let Some(choice) = selection {
                assert_eq!(frame.committed_text.as_ref(), Some(&choice.text), "{at}");
                assert_eq!(raw, &before.raw_input[choice.consumed_len..], "{at}");
            }
            if privacy != SessionPrivacy::Normal {
                assert!(
                    engine.replacements(frame.generation.0, None).is_none(),
                    "{at}"
                );
            }
            for candidate in &frame.candidates {
                assert!(raw.is_char_boundary(candidate.consumed_len), "{at}");
                assert!(
                    candidate.score.is_finite() && candidate.user_preference.is_finite(),
                    "{at}"
                );
                if privacy != SessionPrivacy::Normal {
                    assert_eq!(candidate.user_preference, 0.0, "{at}");
                    assert!(
                        !matches!(
                            candidate.source,
                            CandidateSource::UserPinned | CandidateSource::UserLm
                        ),
                        "{at}"
                    );
                }
            }
            for span in &frame.possible_syllables {
                assert!(
                    span.raw_start < span.raw_end && span.raw_end <= raw.len(),
                    "{at}"
                );
            }
            let mut end = 0;
            for pin in engine.pinned() {
                assert!(
                    end <= pin.raw_start && pin.raw_start < pin.raw_end && pin.raw_end <= raw.len(),
                    "{at}"
                );
                end = pin.raw_end;
            }
            assert!(engine.poll_ai_frame().is_none(), "{at}");
        }
    }
}
