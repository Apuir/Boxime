use boxime_core::{CandidateKind as Kind, EngineConfig, FuzzyPinyinConfig, PinnedSyllable};
use boxime_decoder::{decode_english, decode_qwerty, decode_t9};
use boxime_lexicon::{Lexicon, LexiconBuilder, pinyin::syllable_to_t9};
use std::collections::HashSet;

fn fixture() -> Lexicon {
    let mut b = LexiconBuilder::new();
    for (word, code, w) in [
        ("你", "ni", 1547364),
        ("泥", "ni", 16000),
        ("尼", "ni", 15000),
        ("倪", "ni", 1100),
        ("妮", "ni", 1000),
        ("你", "nǐ", 50),
        ("好", "hao", 800000),
        ("我", "wo", 2100000),
        ("真", "zhen", 94520),
        ("你好", "ni hao", 76730),
        ("拟好", "ni hao", 400),
        ("中国", "zhong guo", 438875),
        ("组合", "zu he", 73171),
        ("啊", "a", 759839),
        ("如同", "ru tong", 10500),
        ("这句话", "zhe ju hua", 67077),
        ("杞人忧天", "qi ren you tian", 904),
        ("自己", "zi ji", 1361523),
        ("哈哈哈哈", "ha ha ha ha", 20184),
        ("为你", "wei ni", 60),
        ("明天", "ming tian", 500),
        ("唐", "tang", 60000),
        ("他", "ta", 200000),
        ("嗯", "ng", 5000),
        ("他嗯", "ta ng", 4000000),
        ("先", "xian", 80000),
        ("西", "xi", 60000),
        ("安", "an", 90000),
        ("西安", "xi an", 5000000),
        ("泥潭", "ni tan", 500),
        ("你先", "ni xian", 18000),
        ("你西安", "ni xi an", 500000),
        ("后来", "hou lai", 90000),
        ("根据", "gen ju", 80000),
        ("后", "hou", 50000),
        ("来", "lai", 50000),
        ("根", "gen", 50000),
        ("据", "ju", 50000),
        ("怎么", "zen me", 92000),
        ("我们", "wo men", 95000),
        ("项目", "xiang mu", 85000),
        ("因为", "yin wei", 88000),
        ("玉米", "yu mi", 70000),
        ("有哦", "you o", 40000),
        ("哦", "o", 300000),
        ("嗯", "n", 500),
        ("播", "bo", 60000),
        ("比", "bi", 5000000),
        ("破", "po", 80000),
        ("什么呢", "shen me ne", 120000),
        ("怎么呢", "zen me ne", 110000),
        ("破灭", "po mie", 65000),
        ("这", "zhe", 120000),
        ("那么", "na me", 300000),
        ("这样", "zhe yang", 280000),
        ("对于", "dui yu", 260000),
        ("细", "xi", 90000),
        ("我的", "wo de", 320000),
        ("的", "de", 2000000),
        ("肥", "fei", 50000),
        ("飞", "fei", 80000),
    ] {
        b.add_pinyin(word, code, w as f32).unwrap();
    }
    b.add_abbrev("简拼干扰", "zhen", 1000000.).unwrap();
    b.add_abbrev("简拼覆盖", "xian", 1000000.).unwrap();
    b.add_abbrev("尾部干扰", "ian", 1000000.).unwrap();
    for (word, w) in [("hello", 80000.), ("help", 20000.), ("helmet", 300.)] {
        b.add_english(word, w).unwrap();
    }
    Lexicon::from_bytes(b.build().unwrap()).unwrap()
}

#[test]
fn qwerty_exact_fuzzy_abbreviation_and_typos() {
    let lex = fixture();
    for (s, expected, abbr) in [
        ("nihao", "你好", false),
        ("ni'hao", "你好", false),
        ("zhongguo", "中国", false),
        ("zongguo", "中国", false),
        ("qryt", "杞人忧天", true),
        ("zjh", "这句话", true),
        ("nihso", "你好", false),
        ("nihoa", "你好", false),
        ("nhao", "你好", true),
    ] {
        let out = decode_qwerty(&lex, s, &[], &Default::default(), 0);
        assert_eq!(out[0].text, expected, "{s} {out:?}");
        assert_eq!(out[0].is_abbreviation, abbr);
        assert_eq!(out[0].consumed_len, s.len());
    }
    let cfg = EngineConfig {
        enable_abbreviation: false,
        enable_typo_correction: false,
        fuzzy: FuzzyPinyinConfig::none(),
        ..Default::default()
    };
    for (s, unexpected) in [("nihso", "你好"), ("zongguo", "中国"), ("qryt", "杞人忧天")] {
        assert!(
            !decode_qwerty(&lex, s, &[], &cfg, 0)
                .iter()
                .any(|c| c.text == unexpected)
        );
    }
}

#[test]
fn nbest_sentences_and_partial_phrases() {
    let lex = fixture();
    let out = decode_qwerty(&lex, "nihaozhongguo", &[], &Default::default(), 0);
    assert_eq!(out[0].text, "你好中国");
    assert_eq!(out[0].kind, Kind::Sentence);
    assert_eq!(out[0].syllable_count, 4);
    assert!(out.iter().any(|c| c.text == "拟好中国"));
    assert!(
        out.iter()
            .any(|c| c.text == "你好" && c.kind == Kind::Phrase && c.consumed_len == 5)
    );
    assert!(out.iter().any(|c| c.text == "你" && c.consumed_len == 2));
    assert_eq!(
        out.iter().map(|c| &c.text).collect::<HashSet<_>>().len(),
        out.len()
    );
}

#[test]
fn t9_full_short_and_fallback_passes() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    for (digits, expected, abbr) in [
        ("94358482", "这句话", false),
        ("64426", "你好", false),
        ("95", "自己", true),
        ("96", "我", false),
        ("64", "你", false),
        ("9436", "真", false),
        ("4444", "哈哈哈哈", true),
    ] {
        let out = decode_t9(&lex, digits, &[], &cfg, 0);
        assert_eq!(out[0].text, expected, "{digits} {out:?}");
        assert_eq!(out[0].is_abbreviation, abbr);
        if digits.len() > 3 && !abbr {
            assert!(out.iter().all(|c| !c.is_abbreviation));
        }
        if digits == "64" {
            assert!(out.iter().any(|c| c.text == "你好" && c.is_abbreviation));
        }
    }
    let cfg = EngineConfig {
        enable_abbreviation: false,
        ..cfg
    };
    assert!(decode_t9(&lex, "4444", &[], &cfg, 0).is_empty());
}

#[test]
fn pinned_spans_are_atomic_on_both_keyboards() {
    let lex = fixture();
    for t9 in [false, true] {
        let decode = if t9 { decode_t9 } else { decode_qwerty };
        for (s, expected) in [("tang", "唐"), ("xian", "先")] {
            let input = if t9 { syllable_to_t9(s) } else { s.to_string() } + "'";
            let pin = PinnedSyllable {
                raw_start: 0,
                raw_end: 4,
                syllable: s.into(),
            };
            let out = decode(&lex, &input, &[pin], &Default::default(), 0);
            assert_eq!(out.len(), 1, "{input} {out:?}");
            assert_eq!(out[0].text, expected);
            assert_eq!(out[0].consumed_len, 5);
            if t9 {
                assert_eq!(out.possible_syllables[0].syllable, s);
                assert!(out.possible_syllables[0].selected);
            } else {
                assert!(out.possible_syllables.is_empty());
            }
        }
        let pin = PinnedSyllable {
            raw_start: 2,
            raw_end: 6,
            syllable: "xian".into(),
        };
        let out = decode(
            &lex,
            if t9 { "649426" } else { "nixian" },
            &[pin],
            &Default::default(),
            0,
        );
        assert_eq!(out[0].text, "你先");
        assert!(
            out.iter()
                .all(|c| !c.text.contains("西安") && !c.text.contains("干扰"))
        );
    }
}

#[test]
fn sidebar_advances_past_lock_and_delimiter() {
    let lex = fixture();
    let pin = PinnedSyllable {
        raw_start: 0,
        raw_end: 2,
        syllable: "ni".into(),
    };
    let out = decode_t9(&lex, "64'426", &[pin], &Default::default(), 0);
    let first = &out.possible_syllables[0];
    assert_eq!(
        (first.raw_start, first.raw_end, first.syllable.as_str()),
        (3, 6, "gan")
    );
    assert_eq!(
        out.possible_syllables
            .iter()
            .take(4)
            .map(|s| s.syllable.as_str())
            .collect::<Vec<_>>(),
        ["gan", "gao", "han", "hao"]
    );
    assert_eq!(out[0].text, "你好");
}

#[test]
fn cumulative_distinct_single_pages() {
    let lex = fixture();
    let cfg = EngineConfig {
        single_char_floor: 2,
        ..Default::default()
    };
    let mut previous = Vec::new();
    for batch in 0..3 {
        let out = decode_qwerty(&lex, "ni", &[], &cfg, batch);
        let page: Vec<_> = out
            .iter()
            .filter(|c| c.kind == Kind::SingleChar)
            .map(|c| c.text.clone())
            .collect();
        assert!(page.starts_with(&previous) && page.len() > previous.len());
        assert_eq!(page.len(), page.iter().collect::<HashSet<_>>().len());
        assert_eq!(out.has_more_singles, batch < 2);
        previous = page;
    }
    assert_eq!(previous, ["你", "泥", "尼", "倪", "妮"]);
}

#[test]
fn english_raw_head_case_and_fuzzy_completions() {
    let lex = fixture();
    for (input, expected) in [
        ("hel", "hello"),
        ("HEL", "HELLO"),
        ("Hel", "Hello"),
        ("hwl", "hello"),
        ("hle", "hello"),
    ] {
        let out = decode_english(&lex, input, &Default::default());
        assert_eq!(out[0].kind, Kind::Raw);
        assert_eq!(out[0].text, input);
        assert_eq!(out[1].text, expected);
    }
    let cfg = EngineConfig {
        english_raw_head: false,
        ..Default::default()
    };
    assert_eq!(decode_english(&lex, "hel", &cfg)[0].text, "hello");
}

#[test]
fn delimiters_prevent_resplitting_and_crossing() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    for (input, expected) in [
        ("tang'", "唐"),
        ("xian'", "先"),
        ("xi'an", "西安"),
        ("nihao'", "你好"),
    ] {
        let out = decode_qwerty(&lex, input, &[], &cfg, 0);
        assert_eq!(out[0].text, expected);
        assert_eq!(out[0].consumed_len, input.len());
        if input == "xian'" {
            assert!(!out.iter().any(|c| c.text == "西安"));
        }
        if input == "xi'an" {
            assert!(!out.iter().any(|c| c.text == "先"));
        }
    }
}

#[test]
fn single_initials_share_the_page_limit() {
    let lex = fixture();
    let cfg = EngineConfig {
        single_char_floor: 2,
        ..Default::default()
    };
    let page = decode_qwerty(&lex, "n", &[], &cfg, 0);
    assert_eq!(page.len(), 2);
    assert!(page.has_more_singles);
    assert_eq!(page[0].text, "你");
    assert!(page[0].is_abbreviation);
}

#[test]
fn t9_pinned_initial_restricts_candidates_and_advances_sidebar() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    let raw = decode_t9(&lex, "45", &[], &cfg, 0);
    assert_eq!(raw[0].text, "后来");
    assert_eq!(raw.preedit, "h'l");
    assert_eq!(raw.possible_syllables[0].syllable, "g");

    let pin_g = PinnedSyllable {
        raw_start: 0,
        raw_end: 1,
        syllable: "g".into(),
    };
    let filtered = decode_t9(&lex, "45", &[pin_g], &cfg, 0);
    assert_eq!(filtered[0].text, "根据");
    assert_eq!(filtered.preedit, "g'j");
    assert!(filtered.iter().all(|c| c.text != "后来"));
    assert_eq!(filtered.possible_syllables[0].syllable, "j");
    assert_eq!(
        (
            filtered.possible_syllables[0].raw_start,
            filtered.possible_syllables[0].raw_end
        ),
        (1, 2)
    );
}

#[test]
fn t9_96_sidebar_includes_both_full_syllables_and_all_digit_initials() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    let raw = decode_t9(&lex, "96", &[], &cfg, 0);
    assert_eq!(raw[0].text, "我");
    let labels: Vec<&str> = raw
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    assert!(labels.contains(&"wo"), "missing wo in {labels:?}");
    for initial in ["w", "x", "y", "z"] {
        assert!(labels.contains(&initial), "missing {initial} in {labels:?}");
    }

    // Pinning 'z' on "96" filters to z-initial phrases ("怎么") and advances sidebar to digit 6.
    let pin_z = PinnedSyllable {
        raw_start: 0,
        raw_end: 1,
        syllable: "z".into(),
    };
    let filtered_z = decode_t9(&lex, "96", &[pin_z], &cfg, 0);
    assert_eq!(filtered_z[0].text, "怎么");
    assert!(filtered_z.iter().all(|c| c.text != "我"));
    let next_labels: Vec<&str> = filtered_z
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    for initial in ["m", "n", "o"] {
        assert!(
            next_labels.contains(&initial),
            "missing {initial} in {next_labels:?}"
        );
    }

    // Pinning 'x' resolves "项目".
    let pin_x = PinnedSyllable {
        raw_start: 0,
        raw_end: 1,
        syllable: "x".into(),
    };
    let filtered_x = decode_t9(&lex, "96", &[pin_x], &cfg, 0);
    assert_eq!(filtered_x[0].text, "项目");

    // Pinning 'y' on "96" MUST keep preedit starting with "y'" and resolve real y-abbrevs
    // ("玉米"), NEVER expanding 'y' into "you'o" ("有哦").
    let pin_y = PinnedSyllable {
        raw_start: 0,
        raw_end: 1,
        syllable: "y".into(),
    };
    let filtered_y = decode_t9(&lex, "96", &[pin_y], &cfg, 0);
    assert_eq!(filtered_y[0].text, "玉米");
    assert_eq!(filtered_y.preedit, "y'm");
    assert!(!filtered_y.preedit.starts_with("you"));
}

#[test]
fn honest_preedit_single_syllable_protection_and_t9_three_key_restraint() {
    let lex = fixture();
    let cfg = EngineConfig::default();

    // 1. Exact single syllable "bo" must NEVER be hijacked by adjacent-key typo "bi" ("比").
    let bo = decode_qwerty(&lex, "bo", &[], &cfg, 0);
    assert_eq!(bo[0].text, "播");
    assert_eq!(bo.preedit, "bo");

    // 2. Fuzzy/typo/mixed-shorthand preedit on 26-key MUST faithfully preserve exact typed letters
    //    (e.g. "zong'guo", "ni'hso", "po'm", "n'hao"), storing expanded dictionary pinyin in `comment`.
    let zong = decode_qwerty(&lex, "zongguo", &[], &cfg, 0);
    assert_eq!(zong[0].text, "中国");
    assert_eq!(zong.preedit, "zong'guo");
    assert_eq!(zong[0].comment.as_deref(), Some("zhong'guo"));

    let typo = decode_qwerty(&lex, "nihso", &[], &cfg, 0);
    assert_eq!(typo[0].text, "你好");
    assert_eq!(typo.preedit, "ni'hso");
    assert_eq!(typo[0].comment.as_deref(), Some("ni'hao"));

    let mixed = decode_qwerty(&lex, "pom", &[], &cfg, 0);
    assert_eq!(mixed[0].text, "破灭");
    assert_eq!(mixed.preedit, "po'm");
    assert_eq!(mixed[0].comment.as_deref(), Some("po'mie"));

    // 3. T9 3-key "766" / "966" must resolve real words ("破灭"/"什么呢", "我们"/"怎么呢"),
    //    NEVER producing artificial 1-digit sentence junk like "破嗯"/"破哦"/"我嗯"/"我哦".
    let t9_766 = decode_t9(&lex, "766", &[], &cfg, 0);
    assert!(
        t9_766[0].text == "破灭" || t9_766[0].text == "什么呢",
        "unexpected 766 head: {:?}",
        t9_766[0]
    );
    assert!(t9_766.iter().all(|c| c.text != "破嗯" && c.text != "破哦"));

    let t9_966 = decode_t9(&lex, "966", &[], &cfg, 0);
    assert_eq!(t9_966[0].text, "我们");
    assert_eq!(t9_966.preedit, "wo'm");
    assert!(t9_966.iter().all(|c| c.text != "我嗯" && c.text != "我哦"));

    // 4. Long T9 sentence with trailing 1-digit initial ("62639439" = "那么这样") MUST prefer
    //    "na'me'zhe'y" ("那么这样") over splitting "9439" into "xi'd'y" ("细对于").
    let t9_long = decode_t9(&lex, "62639439", &[], &cfg, 0);
    assert_eq!(t9_long[0].text, "那么这样");
    assert_eq!(t9_long.preedit, "na'me'zhe'y");
    assert!(t9_long.iter().all(|c| c.text != "那么细对于"));

    // 5. After manually pinning all syllables ("wo" + "de" on "9633"), T9 sidebar MUST stay
    //    anchored on the last segment ("de") with `selected == true` and keep alternatives.
    let pins = [
        PinnedSyllable {
            raw_start: 0,
            raw_end: 2,
            syllable: "wo".into(),
        },
        PinnedSyllable {
            raw_start: 2,
            raw_end: 4,
            syllable: "de".into(),
        },
    ];
    let pinned_all = decode_t9(&lex, "9633", &pins, &cfg, 0);
    assert_eq!(pinned_all[0].text, "我的");
    assert!(!pinned_all.possible_syllables.is_empty());
    assert_eq!(pinned_all.possible_syllables[0].syllable, "de");
    assert!(pinned_all.possible_syllables[0].selected);
    assert_eq!(
        (
            pinned_all.possible_syllables[0].raw_start,
            pinned_all.possible_syllables[0].raw_end
        ),
        (2, 4)
    );
    let side_labels: Vec<&str> = pinned_all
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    assert!(side_labels.contains(&"d") && side_labels.contains(&"f"));
}

#[test]
fn t9_sidebar_includes_every_keycap_letter_for_digits_2_through_9() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    for (digit, expected) in [
        ("2", &["a", "b", "c"][..]),
        ("3", &["d", "e", "f"][..]),
        ("4", &["g", "h", "i"][..]),
        ("5", &["j", "k", "l"][..]),
        ("6", &["m", "n", "o"][..]),
        ("7", &["p", "q", "r", "s"][..]),
        ("8", &["t", "u", "v"][..]),
        ("9", &["w", "x", "y", "z"][..]),
    ] {
        let out = decode_t9(&lex, digit, &[], &cfg, 0);
        let labels: Vec<&str> = out
            .possible_syllables
            .iter()
            .map(|s| s.syllable.as_str())
            .collect();
        for &ch in expected {
            assert!(
                labels.contains(&ch),
                "digit {digit} missing {ch} in {labels:?}"
            );
        }
    }
}

#[test]
fn t9_sidebar_highlights_selected_syllable_in_place_without_reordering() {
    let mut b = LexiconBuilder::new();
    for (word, code, w) in [
        ("天", "tian", 900000.0),
        ("跳", "tiao", 500000.0),
        ("提", "ti", 400000.0),
        ("安", "an", 800000.0),
        ("波", "bo", 500000.0),
        ("奥", "ao", 300000.0),
        ("后来", "hou lai", 90000.0),
        ("根据", "gen ju", 80000.0),
        ("后", "hou", 50000.0),
        ("来", "lai", 50000.0),
        ("根", "gen", 50000.0),
        ("据", "ju", 50000.0),
    ] {
        b.add_pinyin(word, code, w).unwrap();
    }
    let lex = Lexicon::from_bytes(b.build().unwrap()).unwrap();
    let cfg = EngineConfig::default();

    // 1. "8426": selecting "tiao" highlights it at its original position instead of moving it to index 0.
    let raw_8426 = decode_t9(&lex, "8426", &[], &cfg, 0);
    let before_8426: Vec<String> = raw_8426
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    let tiao_idx = before_8426.iter().position(|s| s == "tiao").unwrap();
    assert!(tiao_idx > 0, "expected tiao after tian: {before_8426:?}");
    let pin_tiao = PinnedSyllable {
        raw_start: 0,
        raw_end: 4,
        syllable: "tiao".into(),
    };
    let after_tiao = decode_t9(&lex, "8426", &[pin_tiao], &cfg, 0);
    let after_tiao_labels: Vec<String> = after_tiao
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    assert_eq!(after_tiao_labels, before_8426);
    for (idx, item) in after_tiao.possible_syllables.iter().enumerate() {
        assert_eq!(item.selected, idx == tiao_idx);
    }

    // 2. "8426" + pin "ti" advances to "26", and selecting "ao" highlights "ao" in place.
    let pin_ti = PinnedSyllable {
        raw_start: 0,
        raw_end: 2,
        syllable: "ti".into(),
    };
    let after_ti = decode_t9(&lex, "8426", std::slice::from_ref(&pin_ti), &cfg, 0);
    assert_eq!(after_ti.possible_syllables[0].raw_start, 2);
    let before_26: Vec<String> = after_ti
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    let ao_idx = before_26.iter().position(|s| s == "ao").unwrap();
    assert!(ao_idx > 0, "expected ao after an/bo: {before_26:?}");
    let pin_ao = PinnedSyllable {
        raw_start: 2,
        raw_end: 4,
        syllable: "ao".into(),
    };
    let after_ao = decode_t9(&lex, "8426", &[pin_ti, pin_ao], &cfg, 0);
    let after_ao_labels: Vec<String> = after_ao
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    assert_eq!(after_ao_labels, before_26);
    for (idx, item) in after_ao.possible_syllables.iter().enumerate() {
        assert_eq!(item.selected, idx == ao_idx);
    }

    // A preferred abbreviation must not rearrange individual keycap letters.
    let pin_h = PinnedSyllable {
        raw_start: 0,
        raw_end: 1,
        syllable: "h".into(),
    };
    let after_h = decode_t9(&lex, "45", std::slice::from_ref(&pin_h), &cfg, 0);
    let before_5: Vec<String> = after_h
        .possible_syllables
        .iter()
        .map(|s| s.syllable.clone())
        .collect();
    assert_eq!(before_5, ["j", "k", "l"]);
    for (expected_idx, sym) in [(0, "j"), (1, "k"), (2, "l")] {
        let pin_tail = PinnedSyllable {
            raw_start: 1,
            raw_end: 2,
            syllable: sym.into(),
        };
        let pinned_out = decode_t9(&lex, "45", &[pin_h.clone(), pin_tail], &cfg, 0);
        let labels: Vec<String> = pinned_out
            .possible_syllables
            .iter()
            .map(|s| s.syllable.clone())
            .collect();
        assert_eq!(labels, before_5, "pinning {sym} reordered sidebar");
        for (idx, item) in pinned_out.possible_syllables.iter().enumerate() {
            assert_eq!(item.selected, idx == expected_idx);
        }
    }
}

#[test]
fn t9_sidebar_groups_by_spelling_independently_of_word_frequency() {
    let mut b = LexiconBuilder::new();
    for (word, reading, weight) in [
        ("叫", "jiao", 900000.0),
        ("连", "lian", 400000.0),
        ("见", "jian", 5000.0),
        ("聊", "liao", 1000.0),
        ("家", "jia", 1000000.0),
    ] {
        b.add_pinyin(word, reading, weight).unwrap();
    }
    let lex = Lexicon::from_bytes(b.build().unwrap()).unwrap();
    let out = decode_t9(&lex, "5426", &[], &Default::default(), 0);
    assert_eq!(out[0].text, "叫");
    assert_eq!(out.preedit, "jiao");
    let labels: Vec<_> = out
        .possible_syllables
        .iter()
        .map(|s| s.syllable.as_str())
        .collect();
    assert_eq!(
        labels,
        [
            "jian", "jiao", "lian", "liao", "jia", "lia", "ji", "li", "j", "k", "l"
        ]
    );
    let pin = PinnedSyllable {
        raw_start: 0,
        raw_end: 4,
        syllable: "lian".into(),
    };
    let pinned = decode_t9(&lex, "5426", &[pin], &Default::default(), 0);
    assert!(pinned.possible_syllables[2].selected);
    assert_eq!(pinned[0].text, "连");
    assert!(
        pinned
            .possible_syllables
            .iter()
            .map(|s| s.syllable.as_str())
            .eq(labels)
    );
}

#[test]
fn literal_edges_respect_pins_and_preserve_spelling() {
    let lex = fixture();
    let pin = PinnedSyllable {
        raw_start: 0,
        raw_end: 2,
        syllable: "ni".into(),
    };
    for (s, expected) in [("ni123hao", "你123好"), ("ni'hello", "你hello")] {
        let out = decode_qwerty(&lex, s, std::slice::from_ref(&pin), &Default::default(), 0);
        assert_eq!(out[0].text, expected);
        assert_eq!(out[0].consumed_len, s.len());
        assert_eq!(out.preedit.replace('\'', ""), s.replace('\'', ""));
    }
}

#[test]
fn bounded_edits_preserve_input_and_honor_user_controls() {
    let mut b = LexiconBuilder::new();
    for (text, code, weight) in [
        ("毕竟", "bi jing", 9000.),
        ("北京", "bei jing", 100000.),
        ("明天", "ming tian", 90000.),
        ("你好", "ni hao", 80000.),
        ("微信", "wei xin", 11000.),
        ("中国", "zhong guo", 70000.),
    ] {
        b.add_pinyin(text, code, weight).unwrap();
    }
    let lex = Lexicon::from_bytes(b.build().unwrap()).unwrap();
    let cfg = EngineConfig::default();
    let exact = EngineConfig {
        enable_typo_correction: false,
        enable_abbreviation: false,
        fuzzy: FuzzyPinyinConfig::none(),
        ..Default::default()
    };
    for (input, target) in [
        ("beijng", "北京"),
        ("beijjing", "北京"),
        ("beijqing", "北京"),
        ("mingttian", "明天"),
        ("mimgtiam", "明天"),
        ("weixn", "微信"),
        ("zhongguoo", "中国"),
        ("nhiao", "你好"),
        ("nihaomingttianzhongguo", "你好明天中国"),
    ] {
        let out = decode_qwerty(&lex, input, &[], &cfg, 0);
        assert_eq!(out[0].text, target, "{input}");
        assert_eq!(out.preedit.replace('\'', ""), input);
        assert_eq!(out[0].consumed_len, input.len());
        assert!(out[0].comment.is_some(), "{input}");
        let off = decode_qwerty(&lex, input, &[], &exact, 0);
        assert!(
            !off.iter()
                .any(|c| c.text == target && c.consumed_len == input.len()),
            "{input}"
        );
    }
    let legal = decode_qwerty(&lex, "bijing", &[], &cfg, 0);
    assert_eq!(legal[0].text, "毕竟");
    assert!(legal.iter().any(|c| c.text == "北京"));
    let pin = PinnedSyllable {
        raw_start: 0,
        raw_end: 2,
        syllable: "bi".into(),
    };
    let pinned = decode_qwerty(&lex, "bijing", &[pin], &cfg, 0);
    assert!(pinned.iter().all(|c| c.text != "北京"));
    let separated = decode_qwerty(&lex, "nh'iao", &[], &cfg, 0);
    let prefix = separated.iter().find(|c| c.text == "你好").unwrap();
    assert!(prefix.is_abbreviation);
    assert_eq!(prefix.consumed_len, 3);
    for input in ["644426", "644266"] {
        let out = decode_t9(&lex, input, &[], &cfg, 0);
        assert_eq!(out[0].text, "你好");
        assert_eq!(out[0].consumed_len, input.len());
        assert_eq!(out.preedit, "ni'hao");
        assert!(
            !decode_t9(&lex, input, &[], &exact, 0)
                .iter()
                .any(|c| c.text == "你好" && c.consumed_len == input.len())
        );
    }
}

#[test]
fn seeded_perturbations_have_stable_ids_and_consumption() {
    let lex = fixture();
    let cfg = EngineConfig::default();
    let mut seed = 142857_u32;
    let mut sample = |len: usize| {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        seed as usize % len
    };
    for input in [
        "nihao",
        "mingtian",
        "zhongguo",
        "qirenyoutian",
        "nihaozhongguo",
    ] {
        for _ in 0..30 {
            let mut s = input.as_bytes().to_vec();
            let i = sample(s.len());
            match sample(5) {
                0 => {
                    s.remove(i);
                }
                1 => s.insert(i, s[i]),
                2 => s[i] = b'a' + sample(26) as u8,
                3 => s.swap(i, (i + 1) % input.len()),
                _ => s.insert(i, b'a' + sample(26) as u8),
            }
            let raw = std::str::from_utf8(&s).unwrap();
            let out = decode_qwerty(&lex, raw, &[], &cfg, 0);
            let again = decode_qwerty(&lex, raw, &[], &cfg, 0);
            assert!(out.iter().map(|c| c.id).eq(again.iter().map(|c| c.id)));
            for c in out.iter() {
                assert!((1..=raw.len()).contains(&c.consumed_len));
                assert!(c.score.is_finite());
                assert_eq!(
                    c.pinyin.as_ref().unwrap().replace('\'', ""),
                    &raw[..c.consumed_len]
                );
            }
        }
    }
}

#[test]
fn overlapping_evidence_breaks_sentence_ties_without_reordering_short_words() {
    let mut b = LexiconBuilder::new();
    for (word, reading, weight) in [
        ("我想买", "wo xiang mai", 40_000.),
        ("新书", "xin shu", 10_000.),
        ("心术", "xin shu", 20_000.),
        ("买新书", "mai xin shu", 3_500.),
        ("今天去玩", "jin tian qu wan", 50_000.),
        ("把", "ba", 80_000.),
        ("吧", "ba", 60_000.),
    ] {
        b.add_pinyin(word, reading, weight).unwrap();
    }
    let lex = Lexicon::from_bytes(b.build().unwrap()).unwrap();
    let cfg = EngineConfig::default();
    for (spelling, expected) in [
        ("woxiangmaixinshu", "我想买新书"),
        ("xinshu", "心术"),
        ("jintianquwanba", "今天去玩吧"),
        ("ba", "把"),
    ] {
        assert_eq!(
            decode_qwerty(&lex, spelling, &[], &cfg, 0)[0].text,
            expected
        );
        assert_eq!(
            decode_t9(&lex, &syllable_to_t9(spelling), &[], &cfg, 0)[0].text,
            expected
        );
    }
}
