use boxime_core::FuzzyPinyinConfig;
use boxime_lexicon::{
    LexiconBuilder, MmapLexicon,
    pinyin::*,
    wanxiang::{Dictionary, parse_dict},
};
use std::fs;

#[test]
fn tones_canonical_table_and_digit_trie() {
    assert!(SYLLABLES.len() >= 410 && SYLLABLES.windows(2).all(|p| p[0] < p[1]));
    for (i, s) in SYLLABLES.iter().enumerate() {
        assert_eq!(syllable_id(s), Some(i as SyllableId));
        assert!(s.len() <= MAX_SYLLABLE_LEN);
        assert!(t9_syllables(&syllable_to_t9(s)).contains(&(i as SyllableId)));
    }
    for (raw, key) in [
        ("āáǎà", "a"),
        ("ēéěè", "e"),
        ("ōóǒò", "o"),
        ("ńňǹ", "n"),
        ("ḿ", "m"),
    ] {
        for c in raw.chars() {
            assert_eq!(normalize_pinyin_syllable(&c.to_string()), key);
        }
    }
    for (s, key) in [
        ("NǏ", "ni"),
        ("lǜ", "lv"),
        ("LÜÈ", "lve"),
        ("nǚ", "nv"),
        ("nüe", "nve"),
        ("nu:3", "nv"),
        ("nǵ", "ng"),
        ("èr", "er"),
        ("guó", "guo"),
        ("lū", "lu"),
        ("mǎ!", ""),
        ("hello", ""),
    ] {
        assert_eq!(normalize_pinyin_syllable(s), key);
    }
    assert_eq!(
        syllable_to_t9("abcdefghijklmnopqrstuvwxyz"),
        "22233344455566677778889999"
    );
    assert!(t9_syllables("940").is_empty());
}

#[test]
fn bidirectional_fuzzy_rules_and_keyboard_geometry() {
    let all = FuzzyPinyinConfig {
        h_f: true,
        r_l: true,
        k_g: true,
        r_y: true,
        ..Default::default()
    };
    for (a, b) in [
        ("zhong", "zong"),
        ("chi", "ci"),
        ("shan", "san"),
        ("fan", "fang"),
        ("hen", "heng"),
        ("lin", "ling"),
        ("nan", "lan"),
        ("hu", "fu"),
        ("ri", "li"),
        ("kai", "gai"),
        ("ran", "yan"),
    ] {
        assert!(fuzzy_variants(a, &all).contains(&(b, -0.35)));
        assert!(fuzzy_variants(b, &all).contains(&(a, -0.35)));
        assert!(fuzzy_variants(a, &FuzzyPinyinConfig::none()).is_empty());
    }
    assert!(fuzzy_variants("san", &all).contains(&("shang", -0.70)));
    assert_eq!(qwerty_adjacent_penalty('S', 'a'), Some(-1.6));
    assert!(qwerty_adjacent_penalty('t', 'f').is_some());
    assert!(qwerty_adjacent_penalty('a', 'p').is_none());
}

#[test]
fn wanxiang_roundtrip_and_direct_posting_offsets() {
    let mut builder = LexiconBuilder::new();
    let sample = "---\nname: test\n# header\n...\n\n# ignore\n你\tnǐ\t400\n尼\tní\t20\n你\tnī\t40\n泥\tní\t80\n你好\tnǐ hǎo\t1200\n无效\tbadcode\n";
    assert_eq!(
        parse_dict(sample.as_bytes(), Dictionary::Pinyin, &mut builder).unwrap(),
        5
    );
    let bytes = builder.build().unwrap();
    assert_eq!(&bytes[..8], b"BXLEX001");
    let lex = MmapLexicon::from_bytes(bytes).unwrap();
    let ni = lex.syllable_id("ni").unwrap();
    let hao = lex.syllable_id("hao").unwrap();
    let page = lex.lookup_single_chars(ni, 0, 2);
    assert_eq!(
        page.iter().map(|w| lex.text(w)).collect::<Vec<_>>(),
        ["你", "泥"]
    );
    assert_eq!(page[0].weight, 400.);
    assert_eq!(lex.text(&lex.lookup_single_chars(ni, 2, 2)[0]), "尼");
    assert!(lex.lookup_single_chars(ni, usize::MAX, 1).is_empty());
    assert!(lex.lookup_single_chars(65535, 0, 10).is_empty());
    assert_eq!(
        lex.lookup_single_chars(ni, 1, 1).as_ptr(),
        page[1..].as_ptr()
    );
    assert_eq!(
        lex.text(&lex.lookup_exact_syllables(&[ni, hao], 1)[0]),
        "你好"
    );
    assert_eq!(lex.text(&lex.lookup_abbrev(b"nh", 1)[0]), "你好");
    assert_eq!(lex.text(&lex.lookup_t9_abbrev(b"64", 1)[0]), "你好");
    assert!(lex.t9_syllables("64").contains(&ni));
}

#[test]
fn directory_import_and_file_mapping() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!("dict-{}", std::process::id()));
    fs::create_dir_all(dir.join("dicts")).unwrap();
    for (name, body) in [
        ("zi", "我\twǒ\t1200"),
        ("jichu", "这句话\tzhè jù huà\t222"),
        ("top", "哈哈哈哈\tha ha ha ha"),
        ("abbrev", "杞人忧天\tqryt"),
        ("en", "Hello\thello\t70\nhelp\thelp\t20"),
        ("cn&en", "影子API\tyǐng'zi'API"),
    ] {
        fs::write(
            dir.join("dicts").join(format!("{name}.dict.yaml")),
            format!("---\nname: {name}\n...\n{body}"),
        )
        .unwrap();
    }
    let mut b = LexiconBuilder::new();
    assert_eq!(b.load_dir(&dir).unwrap(), 7);
    let path = dir.join("test.bxlex");
    b.write(&path).unwrap();
    let lex = MmapLexicon::open(path).unwrap();
    assert_eq!(lex.text(&lex.lookup_abbrev(b"qryt", 1)[0]), "杞人忧天");
    assert_eq!(lex.text(&lex.lookup_abbrev(b"zjh", 1)[0]), "这句话");
    assert_eq!(lex.lookup_english_prefix("HEL", 10).len(), 2);
    assert_eq!(
        lex.text(&lex.lookup_english_prefix("yingzi", 1)[0]),
        "影子API"
    );
    drop(lex);
    fs::remove_dir_all(dir).unwrap();
}

#[test]
fn malformed_binary_and_header_are_rejected() {
    let mut builder = LexiconBuilder::new();
    assert!(parse_dict(&b"---\nno terminator"[..], Dictionary::Pinyin, &mut builder).is_err());
    builder.add_pinyin("你", "ni", 1.0).unwrap();
    let mut bytes = builder.build().unwrap();
    for len in [0, 7, 8, 12, bytes.len() - 1] {
        assert!(MmapLexicon::from_bytes(bytes[..len].to_vec()).is_err());
    }
    bytes[8..12].fill(255);
    assert!(MmapLexicon::from_bytes(bytes).is_err());
}

#[test]
fn mapped_code_walk_visits_only_exact_prefixes() {
    let mut builder = LexiconBuilder::new();
    for word in ["g", "git", "GitHub", "GitHubDesktop", "gitconfig", "go"] {
        builder.add_english(word, 1.).unwrap();
    }
    builder.add_english("Git", 20.).unwrap();
    builder
        .add_english_code("Git命令", "gitmingling", 1.)
        .unwrap();
    let lex = MmapLexicon::from_bytes(builder.build().unwrap()).unwrap();
    let scan = |input: &str| {
        let mut out = vec![];
        lex.visit_english_codes(input, 1, |n, entries| {
            assert_eq!(entries.len(), 1);
            out.push((n, lex.text(&entries[0])));
        });
        out
    };
    assert_eq!(scan("GitHubshang"), [(1, "g"), (3, "Git"), (6, "GitHub")]);
    assert_eq!(scan("GITmingling"), [(1, "g"), (3, "Git"), (11, "Git命令")]);
    assert_eq!(scan("GI语言"), [(1, "g")]);
    assert!(scan("x").is_empty());
}
