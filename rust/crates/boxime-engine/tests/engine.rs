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
    let mut e = engine();
    e.update_config(EngineConfig::default()).unwrap();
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
