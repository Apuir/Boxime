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
fn english_space_commits_one_separator_without_changing_the_candidate() {
    let mut e = engine();
    e.set_mode(InputMode::English);
    assert_eq!(input(&mut e, "Hello").candidates[0].text, "Hello");
    let first = e.handle_input(Space);
    assert_eq!(first.committed_text.as_deref(), Some("Hello "));
    assert!(first.raw_input.is_empty() && first.preedit.is_empty());
    e.handle_input(SetContext {
        left_context: "Hello ".into(),
    });
    assert_eq!(input(&mut e, "world").preedit, "world");
    assert_eq!(
        e.handle_input(Enter).committed_text.as_deref(),
        Some("world")
    );
    assert_eq!(e.handle_input(Space).committed_text.as_deref(), Some(" "));

    let frame = input(&mut e, "hel");
    let index = frame
        .candidates
        .iter()
        .position(|c| c.text == "hello")
        .unwrap();
    let tapped = e.handle_input(SelectCandidate { index });
    assert_eq!(tapped.committed_text.as_deref(), Some("hello"));
    e.set_mode(InputMode::PinyinQwerty);
    input(&mut e, "nihao");
    assert_eq!(
        e.handle_input(Space).committed_text.as_deref(),
        Some("你好")
    );
}

#[test]
fn english_space_works_without_a_dictionary_or_raw_candidate() {
    let mut config = cfg();
    config.english_raw_head = false;
    let mut e = BoximeEngine::new(config, None, None, None).unwrap();
    e.set_mode(InputMode::English);
    assert!(input(&mut e, "don't").candidates.is_empty());
    assert_eq!(
        e.handle_input(Space).committed_text.as_deref(),
        Some("don't ")
    );
    e.handle_input(Backspace);
    assert_eq!(input(&mut e, "a").preedit, "a");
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
fn deferred_idle_prediction_warms_silently_then_emits_on_request() {
    let worker = AiWorker::spawn(HeuristicMockBackend, Duration::from_millis(50)).unwrap();
    let deferred_cfg = EngineConfig {
        defer_idle_prediction: true,
        ..EngineConfig::default()
    };
    let mut e = BoximeEngine::new(deferred_cfg, Some(lexicon()), None, None)
        .unwrap()
        .with_ai_worker(worker);

    // Context update silently pre-warms KV cache without popping predictions yet.
    e.handle_input(SetContext {
        left_context: "你".into(),
    });
    std::thread::sleep(Duration::from_millis(25));
    assert!(e.poll_ai_frame().is_none());

    // Once the dwell timer fires RequestIdlePrediction, predictions arrive cleanly.
    let req = e.handle_input(RequestIdlePrediction);
    assert!(req.candidates.is_empty());
    let idle = refined(&mut e);
    assert_eq!(idle.generation, req.generation);
    assert_eq!(idle.stage, FrameStage::AiRefinedFrame1);
    assert_eq!(idle.candidates[0].kind, CandidateKind::Prediction);
    assert_eq!(idle.candidates[0].text, "好");

    // Typing a new key while idle switches straight to normal composing + rescoring.
    let fast = input(&mut e, "hao");
    assert_eq!(fast.raw_input, "hao");
    let res = refined(&mut e);
    assert_eq!(res.generation, fast.generation);
    assert_eq!(res.candidates[0].text, "好");

    // Selecting a candidate under defer_idle_prediction stays silent until dwell triggers.
    assert_eq!(
        e.handle_input(SelectCandidate { index: 0 })
            .committed_text
            .as_deref(),
        Some("好")
    );
    std::thread::sleep(Duration::from_millis(25));
    assert!(e.poll_ai_frame().is_none());

    let req2 = e.handle_input(RequestIdlePrediction);
    let idle2 = refined(&mut e);
    assert_eq!(idle2.generation, req2.generation);
    assert_eq!(idle2.candidates[0].kind, CandidateKind::Prediction);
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
    assert!(
        f.candidates
            .iter()
            .all(|c| c.text != "根据" && c.text != "国家")
    );
    assert!(!f.preedit.bytes().any(|b| (b'2'..=b'9').contains(&b)));
    let before_pin_l: Vec<String> = f
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    let l_idx = before_pin_l.iter().position(|s| s == "l").unwrap();

    // Pinning 'l' on the second digit highlights 'l' in place without reordering the sidebar.
    let f = pin(&mut e, "l");
    assert_eq!(f.candidates[0].text, "后来");
    let after_pin_l: Vec<String> = f
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    assert_eq!(after_pin_l, before_pin_l);
    assert!(f.possible_syllables[l_idx].selected);
    assert_eq!(
        f.possible_syllables.iter().filter(|s| s.selected).count(),
        1
    );

    // Backspace always clears manual syllable pins before deleting typed digits:
    // #1 pops 'l', #2 pops 'h', #3 deletes digit '5'.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "45");
    assert_eq!(e.pinned().len(), 1);
    assert_eq!(e.pinned()[0].syllable, "h");

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "45");
    assert!(e.pinned().is_empty());

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "4");
    assert!(e.pinned().is_empty());
    assert!(!f.candidates.is_empty());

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

    // Backspace always removes manual segmentation (pins / `'`) before typed keys:
    // #1 releases "de", #2 releases "wo" even while "33" is unpinned, #3 deletes '3'.
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9633");
    assert_eq!(e.pinned().len(), 1);
    assert_eq!(e.pinned()[0].syllable, "wo");
    assert!(!f.possible_syllables[0].selected);

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9633");
    assert!(e.pinned().is_empty());

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "963");
    assert!(e.pinned().is_empty());

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "96");

    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9");
}

#[test]
fn backspace_prioritizes_partial_pins_and_explicit_separators_before_typed_keys() {
    let mut e = engine();
    e.set_mode(InputMode::PinyinT9);

    // 1. Partial sidebar pin ("wo" on "9633"): Backspace unpins "wo" before deleting '3'.
    input(&mut e, "9633");
    pin(&mut e, "wo");
    assert_eq!(e.pinned().len(), 1);
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9633");
    assert!(e.pinned().is_empty());
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "963");

    // 2. Explicit Segment key (`'`) mid-input ("94'26"): Backspace removes `'` before deleting '6'.
    e.handle_input(Clear);
    input(&mut e, "94'26");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "9426");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "942");

    // 3a. Pin first ("64" -> pin "ni"), then explicit `'` + "426": `'` sits at/after pin.raw_end,
    //     so Backspace removes `'` first, then "ni", then '6'.
    e.handle_input(Clear);
    input(&mut e, "64");
    pin(&mut e, "ni");
    input(&mut e, "'426");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "64426");
    assert_eq!(e.pinned().len(), 1);
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "64426");
    assert!(e.pinned().is_empty());
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "6442");

    // 3b. Explicit `'` first ("64'426"), then pin "ni" (whose span consumes trailing `'` -> 0..3):
    //     Backspace unpins "ni" first without corrupting span bounds, then removes `'`, then '6'.
    e.handle_input(Clear);
    input(&mut e, "64'426");
    pin(&mut e, "ni");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "64'426");
    assert!(e.pinned().is_empty());
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "64426");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "6442");

    // 4. English apostrophes are literal characters, never treated as pinyin separators.
    e.set_mode(InputMode::English);
    input(&mut e, "don't");
    let f = e.handle_input(Backspace);
    assert_eq!(f.raw_input, "don'");
}

#[test]
fn t9_sidebar_exposes_all_keycap_letters_including_4_ghi_and_8_tuv() {
    let mut e = engine();
    e.set_mode(InputMode::PinyinT9);

    let f8 = input(&mut e, "8");
    let labels8: Vec<&str> = f8
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    assert_eq!(labels8, ["t", "u", "v"]);

    // Pinning 'u' highlights 'u' in place (keeping ["t", "u", "v"] order) and commits 'u'.
    let pinned_u = pin(&mut e, "u");
    assert_eq!(pinned_u.preedit, "u");
    let pinned_labels8: Vec<&str> = pinned_u
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    assert_eq!(pinned_labels8, ["t", "u", "v"]);
    assert!(!pinned_u.possible_syllables[0].selected);
    assert!(pinned_u.possible_syllables[1].selected);
    assert!(!pinned_u.possible_syllables[2].selected);
    let committed_u = e.handle_input(Space);
    assert_eq!(committed_u.committed_text.as_deref(), Some("u"));

    e.handle_input(Clear);
    let f4 = input(&mut e, "4");
    let labels4: Vec<&str> = f4
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    for ch in ["g", "h", "i"] {
        assert!(labels4.contains(&ch), "missing {ch} in {labels4:?}");
    }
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

#[test]
fn personal_words_transactional_import_delete_and_private_visibility() {
    use boxime_core::SessionPrivacy;
    use boxime_ranker::user_lm::words::{PersonalWord, WordCommand::*};
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("personal.db");
    let open = || BoximeEngine::new(cfg(), Some(lexicon()), None, Some(&file)).unwrap();
    let mut e = open();
    let word = PersonalWord {
        word: "NiHao".into(),
        code: "Ni Hao".into(),
        short: "hx".into(),
        weight: 2,
        pinned: true,
        automatic: false,
    };
    e.manage_words(Save {
        entry: word.clone(),
        previous: None,
    })
    .unwrap();
    assert_eq!(input(&mut e, "nihao").candidates[0].text, "NiHao");
    e.handle_input(Space);
    e.reset_user_learning().unwrap();
    assert_eq!(e.manage_words(List).unwrap().entries.len(), 1);
    drop(e);
    let mut e = open();
    e.set_mode(InputMode::PinyinT9);
    assert_eq!(input(&mut e, "64426").candidates[0].text, "NiHao");
    e.handle_input(BeginSession {
        privacy: SessionPrivacy::Private,
    });
    assert!(
        !input(&mut e, "64426")
            .candidates
            .iter()
            .any(|c| c.text == "NiHao")
    );
    e.handle_input(BeginSession {
        privacy: SessionPrivacy::Normal,
    });
    e.set_mode(InputMode::PinyinQwerty);
    assert_eq!(input(&mut e, "hx").candidates[0].text, "NiHao");
    let mut invalid = word.clone();
    invalid.code = "!!!".into();
    let mut first = word.clone();
    first.word = "Test".into();
    assert!(
        e.manage_words(Import {
            entries: vec![first, invalid],
            preferences: vec![],
            overwrite: true
        })
        .is_err()
    );
    assert_eq!(e.manage_words(List).unwrap().entries.len(), 1);
    e.manage_words(Forget {
        words: vec![word.word],
    })
    .unwrap();
    assert!(e.manage_words(List).unwrap().entries.is_empty());
    assert!(!e.snapshot().candidates.iter().any(|c| c.text == "NiHao"));
}

#[test]
fn selecting_several_parts_learns_reading_as_one_and_reset_clears_it() {
    use boxime_ranker::user_lm::words::WordCommand;
    let mut e = engine();
    let first = input(&mut e, "nihao");
    let index = first
        .candidates
        .iter()
        .position(|c| c.text == "泥")
        .unwrap();
    let second = e.handle_input(SelectCandidate { index });
    let index = second
        .candidates
        .iter()
        .position(|c| c.text == "号")
        .unwrap();
    e.handle_input(SelectCandidate { index });
    let entries = e.manage_words(WordCommand::List).unwrap().entries;
    assert_eq!(entries[0].word, "泥号");
    assert_eq!(entries[0].code, "ni'hao");
    assert!(entries[0].automatic);
    assert!(
        input(&mut e, "nh")
            .candidates
            .iter()
            .any(|c| c.text == "泥号")
    );
    e.reset_user_learning().unwrap();
    assert!(
        e.manage_words(WordCommand::List)
            .unwrap()
            .entries
            .is_empty()
    );
}

#[test]
fn local_edits_keep_surrounding_text_until_confirmed() {
    for (mode, raw) in [
        (InputMode::PinyinQwerty, "wonihao"),
        (InputMode::PinyinT9, "9664426"),
    ] {
        let mut e = engine();
        e.set_mode(mode);
        let original = input(&mut e, raw);
        assert_eq!(original.candidates[0].text, "我你好");
        let alternatives = e.handle_input(EditSyllable { index: 1 });
        let index = alternatives
            .candidates
            .iter()
            .position(|c| c.text == "我拟好")
            .unwrap();
        let updated = e.handle_input(SelectCandidate { index });
        assert_eq!(updated.candidates[0].text, "我拟好");
        assert_eq!(updated.raw_input, raw);
        assert!(updated.committed_text.is_none());
        let options = e.handle_input(EditSyllable { index: 2 });
        let index = options
            .candidates
            .iter()
            .position(|c| c.text == "我拟号")
            .unwrap();
        e.handle_input(SelectCandidate { index });
        assert_eq!(e.handle_input(UndoRevision).candidates[0].text, "我拟好");
        assert_eq!(
            e.handle_input(Space).committed_text.as_deref(),
            Some("我拟好")
        );
        assert!(e.handle_input(UndoRevision).candidates.is_empty());
    }
}

#[test]
fn shuangpin_changes_redecode_only_qwerty_and_keep_raw_key_offsets() {
    let config = |layout: &str| EngineConfig {
        shuangpin: layout.to_owned(),
        ..cfg()
    };
    let mut e = BoximeEngine::new(config("flypy"), Some(lexicon()), None, None).unwrap();
    let before = input(&mut e, "nihc");
    assert_eq!(before.candidates[0].text, "你好");
    let changed = e.update_config(config("zrm:hc=ta")).unwrap();
    assert_ne!(before.generation, changed.generation);
    assert_eq!(changed.raw_input, "nihc");
    assert_eq!(changed.candidates[0].pinyin.as_deref(), Some("ni'ta"));
    let i = changed
        .candidates
        .iter()
        .position(|c| c.text == "你")
        .unwrap();
    let partial = e.handle_input(SelectCandidate { index: i });
    assert_eq!(partial.raw_input, "hc");
    assert_eq!(partial.candidates[0].text, "他");
    assert_eq!(e.handle_input(Backspace).raw_input, "h");

    e.set_mode(InputMode::English);
    assert_eq!(input(&mut e, "nihc").candidates[0].text, "nihc");
    e.set_mode(InputMode::PinyinT9);
    input(&mut e, "64426");
    pin(&mut e, "ni");
    let t9 = e.update_config(config("mspy")).unwrap();
    assert_eq!(t9.candidates[0].text, "你好");
    assert_eq!(e.pinned()[0].syllable, "ni");
    e.set_mode(InputMode::PinyinQwerty);
    e.update_config(cfg()).unwrap();
    assert_eq!(input(&mut e, "nihao").candidates[0].text, "你好");
}

#[test]
fn reselect_is_read_only_until_host_confirmation_and_cannot_cross_sessions() {
    use boxime_core::SessionPrivacy;
    for (mode, raw) in [
        (InputMode::PinyinQwerty, "wonihao"),
        (InputMode::PinyinT9, "9664426"),
    ] {
        let mut e = BoximeEngine::new(cfg(), Some(lexicon()), None, None).unwrap();
        e.set_mode(mode);
        input(&mut e, raw);
        let id = e.handle_input(Space).generation.0;
        e.handle_input(SetContext {
            left_context: "我你好".into(),
        });
        let offers = e.replacements(id, Some(1)).unwrap();
        assert_eq!(offers.text, "我你好");
        assert_eq!(offers.raw, raw);
        assert!(offers.options.iter().any(|s| s == "我拟好"));
        assert!(e.snapshot().raw_input.is_empty());
        assert!(!e.finish_replacement(id + 1, Some(1), "我拟好"));
        assert!(!e.finish_replacement(id, Some(1), "任意文本"));
        assert!(e.finish_replacement(id, Some(1), "我拟好"));
        assert!(e.replacements(id, None).is_none());
        input(&mut e, raw);
        let id = e.handle_input(Space).generation.0;
        e.handle_input(BeginSession {
            privacy: SessionPrivacy::Private,
        });
        assert!(e.replacements(id, None).is_none());
        input(&mut e, raw);
        let id = e.handle_input(Space).generation.0;
        assert!(e.replacements(id, None).is_none());
    }
}
