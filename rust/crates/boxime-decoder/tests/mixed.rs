use boxime_core::{EngineConfig, PinnedSyllable};
use boxime_decoder::{decode_english, decode_qwerty};
use boxime_lexicon::{
    Lexicon, LexiconBuilder,
    wanxiang::{Dictionary, parse_dict},
};

fn fixture() -> Lexicon {
    let mut builder = LexiconBuilder::new();
    for (word, py) in [
        ("爱", "ai"),
        ("用", "yong"),
        ("写", "xie"),
        ("工具", "gong ju"),
        ("北京", "bei jing"),
        ("背", "bei"),
    ] {
        builder.add_pinyin(word, py, 150000.).unwrap();
    }
    for word in [
        "AI", "Beijing", "CLI", "Rust", "commit", "Git", "git", "Type-C",
    ] {
        builder.add_english(word, 300.).unwrap();
    }
    // Keep a competing lowercase spelling, as in Wanxiang's English dictionary.
    builder.add_english("rust", 900.).unwrap();
    builder
        .add_english_code("Acme IDE", "acmeide", 50.)
        .unwrap();
    let mixed = "---\nname: mixed\n...\nX助手\tX'zhù'shǒu\n";
    parse_dict(mixed.as_bytes(), Dictionary::Mixed, &mut builder).unwrap();
    Lexicon::from_bytes(builder.build().unwrap()).unwrap()
}

#[test]
fn exact_literal_edges_combine_with_chinese_words_on_both_sides() {
    let lex = fixture();
    for (raw, text) in [
        ("cligongju", "CLI工具"),
        ("yongrustxie", "用Rust写"),
        ("yongcommit", "用commit"),
        ("yongCLI'Xzhushou", "用CLIX助手"),
        ("yongacmeide", "用Acme IDE"),
        ("type-cgongju", "Type-C工具"),
        ("AB123gongju", "AB123工具"),
        ("yongabz123gongju", "用abz123工具"),
        ("yong12345xie", "用12345写"),
        ("yonggIT", "用gIT"),
        ("AI", "AI"),
        ("yongrust'CLI", "用RustCLI"),
    ] {
        let result = decode_qwerty(&lex, raw, &[], &EngineConfig::default(), 0);
        assert_eq!(result[0].text, text, "{raw}");
        assert_eq!(result[0].consumed_len, raw.len());
        assert_eq!(result.preedit.replace('\'', ""), raw.replace('\'', ""));
    }
}

#[test]
fn pinyin_is_protected_and_ambiguities_remain_selectable() {
    let lex = fixture();
    for (raw, primary, alternate) in [
        ("ai", "爱", "AI"),
        ("beijing", "北京", "Beijing"),
        ("git", "Git", "git"),
    ] {
        let result = decode_qwerty(&lex, raw, &[], &EngineConfig::default(), 0);
        assert_eq!(result[0].text, primary);
        assert!(result.iter().any(|c| c.text == alternate));
    }
}

#[test]
fn no_literal_edge_can_cross_a_pin_or_separator() {
    let lex = fixture();
    let pin = PinnedSyllable {
        syllable: "ai".into(),
        raw_start: 0,
        raw_end: 2,
    };
    let cfg = EngineConfig::default();
    let result = decode_qwerty(&lex, "AIgongju", &[pin], &cfg, 0);
    assert_eq!(result[0].text, "爱工具");
    assert!(!result.iter().any(|c| c.text.starts_with("AI")));
    let result = decode_qwerty(&lex, "beij'ing", &[], &cfg, 0);
    assert!(!result.iter().any(|c| c.text == "Beijing"));
}

#[test]
fn english_mode_keeps_brand_casing_and_a_raw_head() {
    let lex = fixture();
    let result = decode_english(&lex, "cl", &EngineConfig::default());
    assert_eq!(result[0].text, "cl");
    assert_eq!(result[1].text, "CLI");
}

#[test]
fn bundled_example_packs_compile_into_the_normal_decoding_indexes() {
    let mut builder = LexiconBuilder::new();
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../word-packs");
    assert!(builder.load_dir(dir).unwrap() >= 200);
    let lex = Lexicon::from_bytes(builder.build().unwrap()).unwrap();
    for (code, word) in [
        ("stm32", "STM32"),
        ("altiumdesigner", "Altium Designer"),
        ("kicad", "KiCad"),
        ("excel", "Excel"),
        ("c++", "C++"),
        ("tensorflow", "TensorFlow"),
        ("yi bu yun xing shi", "异步运行时"),
    ] {
        let out = decode_qwerty(
            &lex,
            &code.replace(' ', ""),
            &[],
            &EngineConfig::default(),
            0,
        );
        assert_eq!(out[0].text, word, "{code}");
    }
}

#[test]
fn rare_english_words_do_not_hide_exact_pinyin_with_an_initial() {
    let mut builder = LexiconBuilder::new();
    builder.add_pinyin("破灭", "po mie", 1000.).unwrap();
    builder.add_english("pom", 11.).unwrap();
    let lex = Lexicon::from_bytes(builder.build().unwrap()).unwrap();
    let result = decode_qwerty(&lex, "pom", &[], &EngineConfig::default(), 0);
    assert_eq!(result[0].text, "破灭");
    assert_eq!(result.preedit, "po'm");
    assert!(result.iter().any(|c| c.text == "pom"));
}
