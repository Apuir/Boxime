use boxime_lexicon::{Lexicon, LexiconBuilder};
use std::{fs, path::Path};

fn deploy(root: &Path) -> Lexicon {
    let mut builder = LexiconBuilder::new();
    builder.load_schema_dir(root, Some("local")).unwrap();
    Lexicon::from_bytes(builder.build().unwrap()).unwrap()
}

#[test]
fn install_update_and_remove_a_pack_without_changing_the_schema() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("target")
        .join(format!("pack-{}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    fs::write(
        dir.join("local.schema.yaml"),
        "translator:\n  dictionary: base\n",
    )
    .unwrap();
    fs::write(dir.join("base.dict.yaml"), "---\n...\n早\tzao\n").unwrap();
    let pack = dir.join("lab.boxime.tsv");
    fs::write(&pack, "# custom\nSoC\tsoc\t1000\n晶圆\tjing yuan\n").unwrap();
    let installed = deploy(&dir);
    assert_eq!(installed.lookup_english_prefix("soc", 1).len(), 1);
    assert_eq!(installed.lookup_abbrev(b"jy", 1).len(), 1);
    fs::write(&pack, "SoC\tsoc\t0\n").unwrap();
    let err = LexiconBuilder::new().load_dir(&dir).unwrap_err();
    assert!(err.to_string().contains("第 1 行"));
    fs::write(&pack, "SoC\tsoc\t2500\n").unwrap();
    assert_eq!(
        deploy(&dir).lookup_english_prefix("soc", 1)[0].weight,
        2500.
    );
    fs::remove_file(pack).unwrap();
    let base = deploy(&dir);
    assert!(base.lookup_english_prefix("soc", 1).is_empty());
    assert!(base.lookup_abbrev(b"jy", 1).is_empty());
    assert_eq!(base.lookup_abbrev(b"z", 1).len(), 1);
    fs::remove_dir_all(dir).unwrap();
}
