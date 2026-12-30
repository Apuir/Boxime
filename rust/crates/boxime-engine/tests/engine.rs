use boxime_ai::{AiWorker, HeuristicMockBackend};
use boxime_core::{
    CandidateKind, EngineConfig, EngineSnapshot, FrameStage, InputMode, KeyInput::*,
};
use boxime_engine::BoximeEngine;
use boxime_lexicon::{LexiconBuilder, MmapLexicon};
use boxime_ranker::{StaticLm, StaticLmBuilder};
use std::{
    path::Path,
    sync::Arc,
    time::{Duration, Instant},
};

fn lexicon() -> Arc<MmapLexicon> {
    let mut b = LexiconBuilder::new();
    for (text, code, weight) in [
        ("你", "ni", 90000),
        ("泥", "ni", 80000),
        ("拟", "ni", 70000),
        ("尼", "ni", 60000),
        ("妮", "ni", 50000),
        ("腻", "ni", 40000),
        ("逆", "ni", 30000),
        ("倪", "ni", 20000),
        ("你好", "ni hao", 90000),
        ("拟好", "ni hao", 60000),
        ("号", "hao", 100000),
        ("好", "hao", 80000),
        ("他", "ta", 90000),
        ("嗯", "ng", 20000),
        ("唐", "tang", 40000),
        ("他嗯", "ta ng", 900000),
        ("西安", "xi an", 900000),
        ("先", "xian", 40000),
        ("自己", "zi ji", 80000),
        ("字", "zi", 900000),
        ("哈哈哈哈", "ha ha ha ha", 100000),
        ("后来", "hou lai", 95000),
        ("好了", "hao le", 85000),
        ("根据", "gen ju", 90000),
        ("国家", "guo jia", 88000),
        ("美丽", "mei li", 86000),
        ("努力", "nu li", 82000),
        ("我", "wo", 210000),
        ("的", "de", 200000),
        ("我的", "wo de", 190000),
    ] {
        b.add_pinyin(text, code, weight as f32).unwrap();
    }
    b.add_english("hello", 10000.).unwrap();
    Arc::new(MmapLexicon::from_bytes(b.build().unwrap()).unwrap())
}

fn cfg() -> EngineConfig {
    EngineConfig {
        npu_enabled: false,
        ..Default::default()
    }
}
fn engine() -> BoximeEngine {
    BoximeEngine::new(cfg(), Some(lexicon()), None, None).unwrap()
}
fn input(e: &mut BoximeEngine, raw: &str) -> EngineSnapshot {
    for ch in raw.chars() {
        let key = match ch {
            '2'..='9' => T9Digit {
                digit: ch as u8 - b'0',
            },
            '\'' => Segment,
            _ => Char { ch },
        };
        e.handle_input(key);
    }
    e.snapshot().clone()
}
fn pin(e: &mut BoximeEngine, name: &str) -> EngineSnapshot {
    let index = e
        .snapshot()
        .possible_syllables
        .iter()
        .position(|s| s.syllable == name)
        .unwrap();
    e.handle_input(SelectPossibleSyllable { index })
}

#[test]
fn undo_demotes_head_immediately_and_reset_restores_it() {
    let mut e = engine();
    assert_eq!(input(&mut e, "nihao").candidates[0].text, "你好");
    assert_eq!(
        e.handle_input(Space).committed_text.as_deref(),
        Some("你好")
    );
    e.handle_input(Backspace);
    let f = input(&mut e, "nihao");
    assert_eq!(f.candidates[0].text, "拟好");
    assert_eq!(f.candidates[1].text, "你好");
    assert!(f.candidates[1].user_preference < 0.);
    e.reset_user_learning().unwrap();
    assert_eq!(e.snapshot().candidates[0].text, "你好");
}

#[test]
fn sqlite_undo_survives_reopen_and_respects_window() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("user.db");
    let open = || BoximeEngine::new(cfg(), Some(lexicon()), None, Some(&db)).unwrap();
    {
        let mut e = open();
        input(&mut e, "ni");
        e.handle_input(SelectCandidate { index: 0 });
        e.handle_input(Backspace);
        assert_eq!(input(&mut e, "ni").candidates[0].text, "泥");
    }
    let mut e = open();
    assert_eq!(input(&mut e, "ni").candidates[0].text, "泥");
    e.reset_user_learning().unwrap();
    e.update_config(EngineConfig {
        undo_window_ms: 0,
        ..cfg()
    })
    .unwrap();
    e.handle_input(SelectCandidate { index: 1 });
    e.handle_input(Backspace);
    assert_eq!(input(&mut e, "ni").candidates[0].text, "泥");
    drop(e);
    assert_eq!(input(&mut open(), "ni").candidates[0].text, "泥");
}

#[test]
fn pins_are_atomic_and_rebase_on_partial_selection() {
    let mut e = engine();
    for (mode, raw, syllable, split) in [
        (InputMode::PinyinQwerty, "tang", "tang", "他嗯"),
        (InputMode::PinyinT9, "9426", "xian", "西安"),
    ] {
        e.set_mode(mode);
        assert!(
            input(&mut e, raw)
                .candidates
                .iter()
                .any(|c| c.text == split)
        );
        let frame = pin(&mut e, syllable);
        assert!(!frame.candidates.is_empty());
        assert!(
            frame
                .candidates
                .iter()
                .all(|c| c.syllable_count == 1 && c.text != split)
        );
        e.handle_input(Backspace);
        assert!(e.pinned().is_empty());
    }
    e.set_mode(InputMode::PinyinQwerty);
    input(&mut e, "ni'xian");
    pin(&mut e, "ni");
    let f = pin(&mut e, "xian");
    let index = f.candidates.iter().position(|c| c.text == "你").unwrap();
    let f = e.handle_input(SelectCandidate { index });
    assert_eq!(f.raw_input, "xian");
    assert_eq!(f.candidates[0].text, "先");
    assert_eq!((e.pinned()[0].raw_start, e.pinned()[0].raw_end), (0, 4));
}

#[test]
fn pages_retain_the_entire_previous_prefix() {
    let mut e = engine();
    e.update_config(EngineConfig {
        primary_block_size: 1,
        single_char_floor: 2,
        ..cfg()
    })
    .unwrap();
    let mut page = input(&mut e, "ni");
    assert!(page.has_more_singles);
    while page.has_more_singles {
        let next = e.handle_input(LoadMoreSingles);
        assert!(next.candidates.starts_with(&page.candidates));
        assert!(next.candidates.len() > page.candidates.len());
        page = next;
    }
    assert!(page.candidates.len() >= 8);
}

#[test]
fn shorthand_t9_restraint_and_fallback() {
    let mut e = engine();
    assert_eq!(input(&mut e, "zj").candidates[0].text, "自己");
    e.set_mode(InputMode::PinyinT9);
    let f = input(&mut e, "64");
    assert_eq!(f.candidates[0].text, "你");
    assert!(
        f.candidates
            .iter()
            .any(|c| c.is_abbreviation && c.text == "你好")
    );
    e.handle_input(Clear);
    let f = input(&mut e, "4444");
    assert_eq!(f.candidates[0].text, "哈哈哈哈");
    assert!(f.candidates[0].is_abbreviation);
}

#[test]
fn static_context_and_literal_commits() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("model.bxlm");
    let mut b = StaticLmBuilder::new();
    b.insert(&["你", "好"], -0.1, 0.).unwrap();
    b.save(&file).unwrap();
    let mut e = BoximeEngine::new(
        cfg(),
        Some(lexicon()),
        Some(Arc::new(StaticLm::open(file).unwrap())),
        None,
    )
    .unwrap();
    e.handle_input(SetContext {
        left_context: "你".into(),
    });
    assert_eq!(input(&mut e, "hao").candidates[0].text, "好");
    assert_eq!(e.handle_input(Enter).committed_text.as_deref(), Some("hao"));
    assert_eq!(
        e.handle_input(CommitPair {
            open: "“".into(),
            close: "”".into()
        })
        .committed_text
        .as_deref(),
        Some("“”")
    );
    assert_eq!(e.handle_input(Space).committed_text.as_deref(), Some(" "));
}

fn refined(e: &mut BoximeEngine) -> EngineSnapshot {
    let start = Instant::now();
    loop {
        if let Some(f) = e.poll_ai_frame() {
            return f;
        }
        assert!(start.elapsed() < Duration::from_secs(2));
        std::thread::yield_now();
    }
}

#[test]
fn ai_only_refines_current_generation_and_never_repeats_commit() {
    let worker = AiWorker::spawn(HeuristicMockBackend, Duration::from_millis(50)).unwrap();
    let mut e = BoximeEngine::new(EngineConfig::default(), Some(lexicon()), None, None)
        .unwrap()
        .with_ai_worker(worker);
    e.handle_input(SetContext {
        left_context: "我".into(),
    });
    e.handle_input(SetContext {
        left_context: "你".into(),
    });
    let fast = input(&mut e, "hao");
    assert_eq!(fast.stage, FrameStage::FastFrame0);
    assert_eq!(fast.candidates[0].text, "号");
    let f = refined(&mut e);
    assert_eq!(f.generation, fast.generation);
    assert_eq!(f.stage, FrameStage::AiRefinedFrame1);
    assert_eq!(f.candidates[0].text, "好");
    assert_eq!(
        e.handle_input(SelectCandidate { index: 0 })
            .committed_text
            .as_deref(),
        Some("好")
    );
    let idle = refined(&mut e);
    assert!(idle.committed_text.is_none());
    assert_eq!(idle.candidates[0].kind, CandidateKind::Prediction);
    e.handle_input(SetContext {
        left_context: "你".into(),
    });
    assert_eq!(refined(&mut e).candidates[0].text, "好");
    e.set_mode(InputMode::English);
    input(&mut e, "hel");
    assert_eq!(refined(&mut e).candidates[0].text, "hel");
    e.update_config(cfg()).unwrap();
    assert!(e.poll_ai_frame().is_none());
}

#[test]
fn default_engine_never_spawns_mock_ai_or_predicts_after_symbols_and_punctuation() {
    // 1. Default production engine with npu_enabled=true and no loaded model
    //    MUST NOT attach HeuristicMockBackend or fabricate Chinese predictions.
    let mut default_eng =
        BoximeEngine::new(EngineConfig::default(), Some(lexicon()), None, None).unwrap();
    let f = default_eng.handle_input(CommitPair {
        open: "(".into(),
        close: ")".into(),
    });
    assert_eq!(f.committed_text.as_deref(), Some("()"));
    assert!(f.candidates.is_empty());
    std::thread::sleep(Duration::from_millis(20));
    assert!(default_eng.poll_ai_frame().is_none());

    // 2. Even when a real AI worker IS attached, committing symbols, pairs,
    //    punctuation, spaces, newlines, or pressing Backspace/Clear MUST NEVER
    //    emit Chinese next-word predictions.
    let worker = AiWorker::spawn(HeuristicMockBackend, Duration::from_millis(50)).unwrap();
    let mut ai_eng = BoximeEngine::new(EngineConfig::default(), Some(lexicon()), None, None)
        .unwrap()
        .with_ai_worker(worker);
    for key in [
        CommitPair {
            open: "(".into(),
            close: ")".into(),
        },
        CommitText { text: "。".into() },
        CommitText { text: "!".into() },
        CommitText { text: "123".into() },
        Space,
        Enter,
        Backspace,
        Clear,
    ] {
        let snap = ai_eng.handle_input(key);
        assert!(snap.candidates.is_empty());
        std::thread::sleep(Duration::from_millis(15));
        assert!(
            ai_eng.poll_ai_frame().is_none(),
            "NWP must stay silent after non-Chinese commits/edits"
        );
    }

    // 3. SetContext ending with punctuation or ASCII must also suppress NWP.
    for ctx in ["你好(", "hello", "123", "你好。"] {
        ai_eng.handle_input(SetContext {
            left_context: ctx.into(),
        });
        std::thread::sleep(Duration::from_millis(15));
        assert!(
            ai_eng.poll_ai_frame().is_none(),
            "NWP must stay silent for context {ctx:?}"
        );
    }

    // 4. English mode must never emit Chinese NWP on idle.
    ai_eng.set_mode(InputMode::English);
    ai_eng.handle_input(SetContext {
        left_context: "你".into(),
    });
    std::thread::sleep(Duration::from_millis(15));
    assert!(ai_eng.poll_ai_frame().is_none());
}

#[test]
fn t9_enter_commits_chinese_candidate_and_never_raw_digits() {
    let mut e = engine();
    e.set_mode(InputMode::PinyinT9);
    input(&mut e, "64426");
    let f = e.handle_input(Enter);
    assert_eq!(f.committed_text.as_deref(), Some("你好"));
    assert!(f.raw_input.is_empty());
    assert!(f.preedit.is_empty());

    // Qwerty Enter while composing keeps standard raw ASCII confirmation.
    e.set_mode(InputMode::PinyinQwerty);
    input(&mut e, "nihao");
    let f = e.handle_input(Enter);
    assert_eq!(f.committed_text.as_deref(), Some("nihao"));
}

#[test]
fn t9_sidebar_initial_pinning_filters_abbrev_and_advances_sidebar() {
    let mut e = engine();
    e.set_mode(InputMode::PinyinT9);
    let f = input(&mut e, "45");
    assert!(f.candidates.iter().any(|c| c.text == "后来"));
    assert!(f.candidates.iter().any(|c| c.text == "根据"));
    assert!(f.possible_syllables.iter().any(|s| s.syllable == "h"));
    assert!(f.possible_syllables.iter().any(|s| s.syllable == "g"));

    // Pinning initial 'h' keeps only h-initial words and advances sidebar to digit 5.
    let f = pin(&mut e, "h");
    assert!(!f.candidates.is_empty());
    assert_eq!(f.candidates[0].text, "后来");
    assert!(f.candidates.iter().all(|c| c.text != "根据" && c.text != "国家"));
    assert!(!f.preedit.bytes().any(|b| (b'2'..=b'9').contains(&b)));
    assert!(f.possible_syllables.iter().any(|s| s.syllable == "l"));

    // Pinning 'l' on the second digit keeps sidebar anchored on 'l' (selected) instead of vanishing.
    let f = pin(&mut e, "l");
    assert_eq!(f.candidates[0].text, "后来");
    assert!(!f.possible_syllables.is_empty());
    assert_eq!(f.possible_syllables[0].syllable, "l");
    assert!(f.possible_syllables[0].selected);

    // Smart T9 Backspace: when all digits are manually pinned, first Backspace pops the last
    // pin ('l') without deleting digit '5'; next Backspace deletes the now-unpinned '5'.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "45");
    assert_eq!(e.pinned().len(), 1);
    assert_eq!(e.pinned()[0].syllable, "h");

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "4");
    assert_eq!(e.pinned().len(), 1);
    assert!(!f.candidates.is_empty());

    // Now all remaining digits ("4") are pinned to 'h'; next Backspace pops 'h' first.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "4");
    assert!(e.pinned().is_empty());

    // Single-letter valid syllables like 'm' on "65" must ALSO match abbrevs ("美丽").
    e.handle_input(Clear);
    let f = input(&mut e, "65");
    assert!(f.candidates.iter().any(|c| c.text == "美丽"));
    assert!(f.candidates.iter().any(|c| c.text == "努力"));
    let f = pin(&mut e, "m");
    assert!(f.candidates.iter().any(|c| c.text == "美丽"));
    assert!(f.candidates.iter().all(|c| c.text != "努力"));
}

#[test]
fn t9_wo_de_sidebar_stays_on_de_and_smart_backspace_releases_pin_before_digits() {
    let mut e = engine();
    e.set_mode(InputMode::PinyinT9);
    input(&mut e, "9633");

    let f = pin(&mut e, "wo");
    assert_eq!(e.pinned().len(), 1);
    assert!(f.possible_syllables.iter().any(|s| s.syllable == "de"));

    let f = pin(&mut e, "de");
    assert_eq!(e.pinned().len(), 2);
    assert_eq!(f.candidates[0].text, "我的");
    assert_eq!(f.preedit, "wo'de");
    assert!(!f.possible_syllables.is_empty());
    assert_eq!(f.possible_syllables[0].syllable, "de");
    assert!(f.possible_syllables[0].selected);

    // All digits pinned -> Backspace #1 releases "de" lock while keeping "9633".
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9633");
    assert_eq!(e.pinned().len(), 1);
    assert_eq!(e.pinned()[0].syllable, "wo");
    assert!(!f.possible_syllables[0].selected);

    // Now "33" is unpinned -> Backspace #2 deletes the last digit '3'.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "963");
    assert_eq!(e.pinned().len(), 1);

    // Backspace #3 deletes the remaining unpinned '3' -> "96" is now fully pinned to "wo".
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "96");
    assert_eq!(e.pinned().len(), 1);
    assert_eq!(f.possible_syllables[0].syllable, "wo");
    assert!(f.possible_syllables[0].selected);

    // Backspace #4 releases "wo" lock while keeping "96".
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "96");
    assert!(e.pinned().is_empty());

    // Backspace #5 deletes '6'.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9");
}

#[test]
fn demote_candidate_immediately_drops_head_and_persists() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("demote.db");
    let mut e = BoximeEngine::new(cfg(), Some(lexicon()), None, Some(&db)).unwrap();
    let first = input(&mut e, "hao");
    assert_eq!(first.candidates[0].text, "号");
    let second_text = first.candidates[1].text.clone();

    let demoted = e.handle_input(DemoteCandidate { index: 0 });
    assert_eq!(demoted.candidates[0].text, second_text);
    assert_eq!(demoted.candidates[1].text, "号");
    assert!(demoted.candidates[1].user_preference < 0.0);

    // Persists across engine restart.
    drop(e);
    let mut reopened = BoximeEngine::new(cfg(), Some(lexicon()), None, Some(&db)).unwrap();
    let after = input(&mut reopened, "hao");
    assert_eq!(after.candidates[0].text, second_text);
}

#[test]
fn emoji_injection_and_opencc_directory_overlay_work() {
    let dir = tempfile::tempdir().unwrap();
    let opencc_sub = dir.path().join("opencc").join("custom");
    std::fs::create_dir_all(&opencc_sub).unwrap();
    std::fs::write(opencc_sub.join("my_emoji.txt"), "你好\t你好 🫡\n").unwrap();

    let mut e = BoximeEngine::new(cfg(), Some(lexicon()), None, None).unwrap();
    let frame = input(&mut e, "nihao");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::Emoji),
        "expected built-in emoji candidate for 你好"
    );

    e.reload_lexicon(None, Some(&dir.path().join("opencc")))
        .unwrap();
    e.handle_input(Clear);
    let frame_custom = input(&mut e, "nihao");
    assert!(
        frame_custom.candidates.iter().any(|c| c.text == "🫡"),
        "expected recursive opencc/*emoji*.txt overlay to take effect"
    );

    let mut disabled = cfg();
    disabled.enable_emoji_candidates = false;
    e.update_config(disabled).unwrap();
    e.handle_input(Clear);
    let frame_off = input(&mut e, "nihao");
    assert!(
        !frame_off
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::Emoji),
        "disabled emoji candidates must not inject emojis"
    );
}

#[test]
fn native_session_roundtrip_when_installed() {
    let shared = Path::new("/usr/share/rime-data");
    if !shared.join("build/luna_pinyin.schema.yaml").is_file()
        || !Path::new("/usr/lib/librime.so.1").exists()
    {
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("default.custom.yaml"),
        "patch:\n  schema_list:\n    - schema: luna_pinyin\n",
    )
    .unwrap();
    let mut e =
        BoximeEngine::open(cfg(), None, None, None, Some(shared), Some(dir.path())).unwrap();
    let f = e.set_mode(InputMode::RimeNative {
        schema_id: "luna_pinyin".into(),
    });
    assert_eq!(f.backend_tag, "rime");
    let f = input(&mut e, "nihao");
    assert_eq!(f.raw_input, "nihao");
    assert_eq!(f.candidates[0].kind, CandidateKind::RimeNative);
    assert!(
        e.handle_input(SelectCandidate { index: 0 })
            .committed_text
            .is_some()
    );
}
