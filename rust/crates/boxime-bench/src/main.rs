mod compare;

use boxime_core::{CandidateKind, EngineConfig, InputMode, KeyInput};
use boxime_engine::BoximeEngine;
use boxime_lexicon::LexiconBuilder;
use serde::Deserialize;
use std::{
    collections::BTreeMap,
    env,
    error::Error,
    fs,
    io::{self, BufRead, Write},
    path::Path,
    process::ExitCode,
    time::{Duration, Instant},
};

type Result<T> = std::result::Result<T, Box<dyn Error>>;
const USAGE: &str = "boxime-bench compile --rime-dir DIR --out FILE.bxlex
boxime-bench eval --lexicon FILE.bxlex --cases CASES.json [--lm FILE.bxlm]
boxime-bench compare-typos --lexicon FILE.bxlex --cases FILE_OR_DIR [--lm FILE.bxlm]
boxime-bench stress --lexicon FILE.bxlex [--rounds N] [--pause-ms N]
boxime-bench repl --lexicon FILE.bxlex [--mode qwerty|t9|english]";

fn main() -> ExitCode {
    match run(env::args().skip(1)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("boxime-bench: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(mut args: impl Iterator<Item = String>) -> Result<()> {
    let cmd = args.next().ok_or(USAGE)?;
    let allowed: &[&str] = match cmd.as_str() {
        "compile" => &["--rime-dir", "--out"],
        "eval" | "compare-typos" => &["--lexicon", "--cases", "--lm"],
        "repl" => &["--lexicon", "--mode"],
        "stress" => &["--lexicon", "--rounds", "--pause-ms"],
        "-h" | "--help" => {
            println!("{USAGE}");
            return Ok(());
        }
        _ => return Err(USAGE.into()),
    };
    let mut flags = BTreeMap::new();
    while let Some(key) = args.next() {
        if !allowed.contains(&key.as_str()) || flags.contains_key(&key) {
            return Err(format!("unknown or repeated option {key}\n{USAGE}").into());
        }
        let value = args
            .next()
            .filter(|s| !s.is_empty() && !s.starts_with("--"))
            .ok_or_else(|| format!("missing value for {key}"))?;
        flags.insert(key, value);
    }
    let need = |key: &str| {
        flags
            .get(key)
            .ok_or_else(|| format!("missing {key}\n{USAGE}"))
    };
    if cmd == "compile" {
        let (dir, out) = (need("--rime-dir")?, need("--out")?);
        let start = Instant::now();
        let mut builder = LexiconBuilder::new();
        let count = builder.load_dir(dir)?;
        if count == 0 {
            return Err("no usable dictionary entries".into());
        }
        let bytes = builder.build()?;
        // A reader may still have the previous lexicon mapped.
        let tmp = format!("{out}.{}.tmp", std::process::id());
        let mut file = fs::File::create_new(&tmp)?;
        if let Err(e) = file.write_all(&bytes).and_then(|_| fs::rename(&tmp, out)) {
            let _ = fs::remove_file(&tmp);
            return Err(e.into());
        }
        println!(
            "Compiled {count} entries, {} bytes in {:.3} s",
            bytes.len(),
            start.elapsed().as_secs_f64()
        );
        return Ok(());
    }
    let config = EngineConfig {
        npu_enabled: false,
        ..Default::default()
    };
    let open_start = Instant::now();
    let lexicon = Path::new(need("--lexicon")?);
    let lm = flags.get("--lm").map(Path::new);
    let open = |cfg| BoximeEngine::open(cfg, Some(lexicon), lm, None, None, None);
    let mut engine = open(config.clone())?;
    if cmd == "compare-typos" {
        let mut disabled = open(EngineConfig {
            enable_typo_correction: false,
            ..config
        })?;
        return compare::report(&mut disabled, &mut engine, Path::new(need("--cases")?));
    }
    if cmd == "stress" {
        let open_us = open_start.elapsed().as_micros();
        let rounds = flags
            .get("--rounds")
            .map_or("10", String::as_str)
            .parse::<usize>()?;
        println!("Engine open: {open_us} us (mmap and validation, filesystem cache not flushed)");
        let pause_ms = flags
            .get("--pause-ms")
            .map_or("0", String::as_str)
            .parse::<u16>()?;
        return stress(&mut engine, rounds, Duration::from_millis(pause_ms.into()));
    }
    if cmd == "eval" {
        let cases: Vec<Case> = serde_json::from_slice(&fs::read(need("--cases")?)?)?;
        evaluate(&mut engine, cases)
    } else {
        let name = flags.get("--mode").map_or("qwerty", String::as_str);
        let mode = parse_mode(name)?;
        for line in io::stdin().lock().lines() {
            let line = line?;
            if line.trim().is_empty() {
                continue;
            }
            let mut latency = vec![];
            if let Err(e) = type_input(
                &mut engine,
                &mode,
                line.trim(),
                &mut latency,
                Duration::ZERO,
            ) {
                eprintln!("{e}");
                continue;
            }
            let frame = engine.snapshot();
            println!(
                "{}  [{} us]  {}",
                frame.preedit,
                frame.latency_us,
                frame
                    .candidates
                    .iter()
                    .take(10)
                    .map(|c| c.text.as_str())
                    .collect::<Vec<_>>()
                    .join("  ")
            );
        }
        Ok(())
    }
}

fn parse_mode(name: &str) -> Result<InputMode> {
    match name {
        "qwerty" => Ok(InputMode::PinyinQwerty),
        "english" => Ok(InputMode::English),
        "t9" => Ok(InputMode::PinyinT9),
        _ => Err(format!("unknown mode {name}").into()),
    }
}

fn type_input(
    engine: &mut BoximeEngine,
    mode: &InputMode,
    input: &str,
    times: &mut Vec<u64>,
    pause: Duration,
) -> Result<()> {
    engine.set_mode(mode.clone());
    for ch in input.chars() {
        let key = match (mode, ch) {
            (InputMode::PinyinT9 | InputMode::PinyinQwerty, '\'') => KeyInput::Segment,
            (InputMode::PinyinT9, '2'..='9') => KeyInput::T9Digit {
                digit: ch as u8 - b'0',
            },
            (InputMode::PinyinT9, _) => return Err(format!("invalid T9 input {input}").into()),
            _ => KeyInput::Char { ch },
        };
        wait_between_keys(pause);
        times.push(engine.handle_input(key).latency_us);
    }
    Ok(())
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Expected {
    One(String),
    Any(Vec<String>),
}
impl Expected {
    fn words(&self) -> &[String] {
        match self {
            Self::One(s) => std::slice::from_ref(s),
            Self::Any(v) => v,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    bucket: String,
    mode: String,
    input: String,
    expected: Expected,
    #[serde(default = "first")]
    max_rank: usize,
    #[serde(default)]
    required: bool,
    #[serde(default)]
    pinned: Vec<String>,
}
fn first() -> usize {
    1
}

#[derive(Default)]
struct Stats {
    cases: usize,
    hits: [usize; 3],
    times: Vec<u64>,
}

impl Stats {
    fn add(&mut self, rank: Option<usize>, times: &[u64]) {
        self.cases += 1;
        for (hits, k) in self.hits.iter_mut().zip([1, 3, 5]) {
            *hits += usize::from(rank.is_some_and(|r| r <= k));
        }
        self.times.extend_from_slice(times);
    }

    fn report(&mut self, name: &str) {
        let [a, b, c] = self.hits.map(|hits| 100. * hits as f64 / self.cases as f64);
        let [p, q, r, s, max] = percentiles(&mut self.times);
        println!(
            "{name:<16} {:>5} {a:>7.2}% {b:>7.2}% {c:>7.2}% {:>6} {p:>6} {q:>6} {r:>6} {s:>6} {max:>7}",
            self.cases,
            self.times.len()
        );
    }
}

fn percentiles(times: &mut [u64]) -> [u64; 5] {
    times.sort_unstable();
    [50, 90, 95, 99, 100].map(|p| times[(p * times.len()).div_ceil(100) - 1])
}

// Pausing outside the Frame 0 clock lets mobile cores idle between actions.
fn wait_between_keys(pause: Duration) {
    if !pause.is_zero() {
        std::thread::sleep(pause);
    }
}

fn stress(engine: &mut BoximeEngine, rounds: usize, pause: Duration) -> Result<()> {
    if !(1..=1000).contains(&rounds) {
        return Err("rounds must be in 1..=1000".into());
    }
    const SENTENCE: &str = "jintianxiabanyihouwomenyiqiquchaoshimaishuiguo";
    let digits = boxime_lexicon::pinyin::syllable_to_t9(SENTENCE);
    let mut samples = BTreeMap::<&str, Vec<u64>>::new();
    for _ in 0..rounds {
        for (mode, input, typing, deletion) in [
            (
                InputMode::PinyinQwerty,
                SENTENCE,
                "qwerty_type",
                "qwerty_erase",
            ),
            (InputMode::PinyinT9, digits.as_str(), "t9_type", "t9_erase"),
            (
                InputMode::English,
                "Application",
                "english_type",
                "english_erase",
            ),
        ] {
            type_input(
                engine,
                &mode,
                input,
                samples.entry(typing).or_default(),
                pause,
            )?;
            if engine.snapshot().raw_input != input {
                return Err(format!("{typing} diverged before deletion").into());
            }
            let times = samples.entry(deletion).or_default();
            for (i, _) in input.char_indices().rev() {
                wait_between_keys(pause);
                let frame = engine.handle_input(KeyInput::Backspace);
                times.push(frame.latency_us);
                if frame.raw_input != input[..i] || frame.committed_text.is_some() {
                    return Err(format!("{deletion} diverged at key {i}").into());
                }
            }
        }
        for mode in [InputMode::PinyinQwerty, InputMode::English]
            .into_iter()
            .cycle()
            .take(20)
        {
            wait_between_keys(pause);
            let generation = engine.handle_input(KeyInput::Char { ch: 'a' }).generation;
            wait_between_keys(pause);
            let frame = engine.set_mode(mode);
            samples
                .entry("mode_switch")
                .or_default()
                .push(frame.latency_us);
            if frame.generation == generation
                || !frame.raw_input.is_empty()
                || !frame.candidates.is_empty()
            {
                return Err("mode switch retained composition or generation".into());
            }
        }
    }
    println!(
        "Frame 0, microseconds per action, {rounds} rounds, {} ms pause, no neural model",
        pause.as_millis()
    );
    println!("Operation          Keys    P50    P90    P95    P99     Max   >=5ms");
    for (name, mut times) in samples {
        let [p, q, r, s, max] = percentiles(&mut times);
        println!(
            "{name:<16} {:>6} {p:>6} {q:>6} {r:>6} {s:>6} {max:>7} {:>7}",
            times.len(),
            times.iter().filter(|&&us| us >= 5000).count()
        );
    }
    if let Ok(status) = fs::read_to_string("/proc/self/status") {
        for line in status
            .lines()
            .filter(|s| s.starts_with("VmRSS:") || s.starts_with("VmHWM:"))
        {
            println!("{line}");
        }
    }
    Ok(())
}

fn run_case(engine: &mut BoximeEngine, case: &Case, times: &mut Vec<u64>) -> Result<Option<usize>> {
    let mode = parse_mode(&case.mode)?;
    let expected = case.expected.words();
    if case.input.is_empty()
        || case.bucket.is_empty()
        || expected.is_empty()
        || expected.iter().any(String::is_empty)
        || case.max_rank == 0
    {
        return Err(format!("invalid case {}", case.input).into());
    }
    type_input(engine, &mode, &case.input, times, Duration::ZERO)?;
    let mut locked = true;
    for pin in &case.pinned {
        let Some(index) = engine
            .snapshot()
            .possible_syllables
            .iter()
            .position(|s| s.syllable == *pin)
        else {
            locked = false;
            break;
        };
        times.push(
            engine
                .handle_input(KeyInput::SelectPossibleSyllable { index })
                .latency_us,
        );
    }
    let candidates = &engine.snapshot().candidates;
    if !case.pinned.is_empty()
        && engine
            .pinned()
            .last()
            .is_some_and(|p| p.raw_end == case.input.len())
    {
        locked &= candidates
            .iter()
            .all(|c| c.syllable_count <= case.pinned.len() && !c.is_abbreviation);
    }
    let rank = candidates
        .iter()
        .position(|c| locked && c.consumed_len == case.input.len() && expected.contains(&c.text))
        .map(|i| i + 1);
    Ok(rank)
}

fn evaluate(engine: &mut BoximeEngine, cases: Vec<Case>) -> Result<()> {
    if cases.is_empty() {
        return Err("empty case set".into());
    }
    let mut buckets = BTreeMap::<String, Stats>::new();
    let mut total = Stats::default();
    let (mut singles, mut slots, mut failures) = (0, 0, 0);
    for case in cases {
        let mut times = vec![];
        let rank = run_case(engine, &case, &mut times)?;
        let candidates = &engine.snapshot().candidates;
        if case.required && rank.is_none_or(|r| r > case.max_rank) {
            failures += 1;
            eprintln!(
                "{} {} expected {:?} within top {}, got {:?}",
                case.bucket,
                case.input,
                case.expected.words(),
                case.max_rank,
                candidates
                    .iter()
                    .take(5)
                    .map(|c| &c.text)
                    .collect::<Vec<_>>()
            );
        }
        if engine.snapshot().mode == InputMode::PinyinT9
            && (case.bucket == "short_t9" || case.input.len() <= 3)
        {
            for candidate in candidates.iter().take(5) {
                slots += 1;
                singles += usize::from(candidate.kind == CandidateKind::SingleChar);
            }
        }
        buckets.entry(case.bucket).or_default().add(rank, &times);
        total.add(rank, &times);
    }
    println!(
        "Bucket           Cases    Top-1    Top-3    Top-5   Keys    P50    P90    P95    P99     Max  (us/key)"
    );
    for (name, stats) in &mut buckets {
        stats.report(name);
    }
    total.report("Overall");
    if slots > 0 {
        println!(
            "Short-T9 single-char top-5 ratio: {singles}/{slots} ({:.2}%)",
            100. * singles as f64 / slots as f64
        );
    } else {
        println!("Short-T9 single-char top-5 ratio: n/a");
    }
    if failures != 0 {
        return Err(format!("{failures} required case(s) failed").into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nearest_rank_latency_and_top_k() {
        let mut stats = Stats::default();
        stats.add(Some(3), &(1..=100).rev().collect::<Vec<_>>());
        stats.add(None, &[]);
        assert_eq!(percentiles(&mut stats.times), [50, 90, 95, 99, 100]);
        assert_eq!(percentiles(&mut [42]), [42; 5]);
        assert_eq!(stats.hits, [0, 1, 1]);
    }

    #[test]
    fn stress_checks_mode_and_backspace_transitions() {
        let mut engine = BoximeEngine::new(
            EngineConfig {
                npu_enabled: false,
                ..Default::default()
            },
            None,
            None,
            None,
        )
        .unwrap();
        assert!(stress(&mut engine, 0, Duration::ZERO).is_err());
        assert!(stress(&mut engine, 1001, Duration::ZERO).is_err());
        stress(&mut engine, 1, Duration::ZERO).unwrap();
        assert!(engine.snapshot().raw_input.is_empty());
    }

    #[test]
    fn required_rank_bound_controls_exit_status() {
        let mut b = LexiconBuilder::new();
        b.add_english("hello", 10.).unwrap();
        let lex = boxime_lexicon::MmapLexicon::from_bytes(b.build().unwrap()).unwrap();
        let mut e = BoximeEngine::new(
            EngineConfig {
                npu_enabled: false,
                ..Default::default()
            },
            Some(lex.into()),
            None,
            None,
        )
        .unwrap();
        let case = |required: bool, max_rank: usize| Case {
            mode: "english".into(),
            bucket: "test".into(),
            input: "hel".into(),
            expected: Expected::One("hello".into()),
            pinned: vec![],
            required,
            max_rank,
        };
        assert!(evaluate(&mut e, vec![case(true, 1)]).is_err());
        assert!(evaluate(&mut e, vec![case(false, 1), case(true, 2)]).is_ok());
    }

    #[test]
    fn validates_corpus_and_cli() {
        let cases: Vec<Case> =
            serde_json::from_str(include_str!("../../../../bench/cases/core_cases.json")).unwrap();
        assert!(cases.len() >= 100);
        for case in cases {
            parse_mode(&case.mode).unwrap();
            assert!(!case.expected.words().is_empty());
        }
        for args in [
            "eval --lexicon",
            "compile --out a --out b",
            "repl --unknown flag",
        ] {
            assert!(run(args.split_whitespace().map(String::from)).is_err());
        }
    }
}
