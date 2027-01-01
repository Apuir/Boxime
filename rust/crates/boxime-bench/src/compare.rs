//! Paired ablation. Improvements must never cancel out regressions in other cases.
use super::{BoximeEngine, Case, Result, run_case};
use std::{collections::BTreeMap, fs, path::Path};

#[derive(Default)]
struct Pairs {
    count: usize,
    off_hits: usize,
    gains: usize,
    losses: usize,
    top_five_losses: usize,
}

impl Pairs {
    fn add(&mut self, off: Option<usize>, on: Option<usize>) {
        self.count += 1;
        self.off_hits += usize::from(off == Some(1));
        self.gains += usize::from(off != Some(1) && on == Some(1));
        self.losses += usize::from(off == Some(1) && on != Some(1));
        self.top_five_losses +=
            usize::from(off.is_some_and(|i| i <= 5) && on.is_none_or(|i| i > 5));
    }

    fn print(&self, bucket: &str) {
        let off = self.off_hits;
        let on = off - self.losses + self.gains;
        let rate = if off == 0 {
            "n/a".to_owned()
        } else {
            format!("{:.2}%", 100. * self.losses as f64 / off as f64)
        };
        println!(
            "{bucket:<18} {:>5} {off:>6} {on:>6} {:>7} {:>6} {rate:>8} {:>7}",
            self.count, self.gains, self.losses, self.top_five_losses
        );
    }
}

pub(super) fn report(off: &mut BoximeEngine, on: &mut BoximeEngine, input: &Path) -> Result<()> {
    let paths = if input.is_dir() {
        let mut paths = fs::read_dir(input)?
            .map(|item| item.map(|entry| entry.path()))
            .collect::<std::io::Result<Vec<_>>>()?;
        paths.retain(|p| p.extension().is_some_and(|ext| ext == "json"));
        paths.sort();
        paths
    } else {
        vec![input.to_owned()]
    };
    let mut buckets = BTreeMap::<String, Pairs>::new();
    let mut overall = Pairs::default();
    let mut clean = Pairs::default();
    let mut times = Vec::new();
    const CLEAN: &[&str] = &[
        "daily",
        "sentences",
        "clean_control",
        "chat_full",
        "terms",
        "heldout_clean",
    ];
    for path in paths {
        let cases: Vec<Case> = serde_json::from_slice(&fs::read(&path)?)?;
        if cases.is_empty() {
            return Err(format!("empty case set: {}", path.display()).into());
        }
        for case in cases {
            times.clear();
            let before = run_case(off, &case, &mut times)?;
            let after = run_case(on, &case, &mut times)?;
            overall.add(before, after);
            if case.mode == "qwerty" && CLEAN.contains(&case.bucket.as_str()) {
                clean.add(before, after);
            }
            if before == Some(1) && after != Some(1) {
                eprintln!(
                    "top-1 lost: {} {} (new rank: {after:?})",
                    case.bucket, case.input
                );
            }
            buckets.entry(case.bucket).or_default().add(before, after);
        }
    }
    if overall.count == 0 {
        return Err("no JSON cases found".into());
    }
    println!("Typo correction off vs default. Top-1 hits with full key consumption only.");
    println!(
        "Loss% = lost top-1 / off top-1. Lost@5 counts former top-5 hits dropped beyond five."
    );
    println!("Bucket             Cases    Off     On  Gained   Lost    Loss%  Lost@5");
    for (name, pairs) in buckets {
        pairs.print(&name);
    }
    overall.print("Overall");
    if clean.count > 0 {
        clean.print("Clean QWERTY");
        println!(
            "Clean QWERTY buckets: {} (includes repeated inputs)",
            CLEAN.join(", ")
        );
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Expected;
    use boxime_lexicon::{LexiconBuilder, MmapLexicon};

    #[test]
    fn equal_headline_rates_can_hide_losses() {
        let mut pairs = Pairs::default();
        for (off, on) in [
            (Some(1), Some(3)),
            (Some(1), None),
            (None, Some(1)),
            (Some(2), Some(1)),
        ] {
            pairs.add(off, on);
        }
        assert_eq!((pairs.count, pairs.off_hits), (4, 2));
        assert_eq!(
            (pairs.gains, pairs.losses, pairs.top_five_losses),
            (2, 2, 1)
        );
    }

    #[test]
    fn prefix_match_cannot_be_a_hit() {
        let mut b = LexiconBuilder::new();
        b.add_pinyin("你", "ni", 1000.).unwrap();
        b.add_pinyin("你好", "ni hao", 9000.).unwrap();
        let lex = MmapLexicon::from_bytes(b.build().unwrap()).unwrap();
        let mut engine =
            BoximeEngine::new(Default::default(), Some(lex.into()), None, None).unwrap();
        let mut case = Case {
            mode: "qwerty".into(),
            bucket: "test".into(),
            input: "nihao".into(),
            expected: Expected::One("你".into()),
            max_rank: 1,
            required: false,
            pinned: vec![],
        };
        assert_eq!(run_case(&mut engine, &case, &mut vec![]).unwrap(), None);
        assert!(
            engine
                .snapshot()
                .candidates
                .iter()
                .any(|c| c.text == "你" && c.consumed_len == 2)
        );
        case.expected = Expected::Any(vec!["你".into(), "你好".into()]);
        assert_eq!(run_case(&mut engine, &case, &mut vec![]).unwrap(), Some(1));
    }
}
