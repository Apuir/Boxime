//! Five-stroke lookup, independent of the current IME scheme and Google's model.
//! Called on a background isolate. Never takes the typing engine's mutex.
use super::{guard, json, parse, path};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    ffi::c_char,
    fs::File,
    io::Read,
    path::{Path, PathBuf},
    sync::Mutex,
    time::SystemTime,
};

const LIMIT: usize = 96;
const MAX_ROWS: usize = 160_000;

#[derive(Default, Deserialize)]
#[serde(default)]
struct Request {
    code: String,
    ink: Vec<Vec<[f32; 2]>>,
    character: Option<char>,
}

#[derive(Serialize)]
struct Candidate<'a> {
    text: char,
    pinyin: &'a str,
    code: &'a str,
}

#[derive(Serialize)]
struct Response<'a> {
    code: String,
    corrected: bool,
    candidates: Vec<Candidate<'a>>,
}

struct Entry {
    text: char,
    code: Box<str>,
    frequency: u32,
    pinyin: Box<str>,
}

struct Dictionary(Vec<Entry>);

fn valid(code: &str) -> bool {
    code.len() <= LIMIT && code.bytes().all(|b| b"HSPNZ".contains(&b))
}

fn one(text: &str) -> Option<char> {
    let mut it = text.chars();
    let ch = it.next()?;
    (it.next().is_none() && ch >= '\u{3400}').then_some(ch)
}

fn read(path: &Path, bound: u64) -> Option<String> {
    let f = File::open(path).ok()?;
    let meta = f.metadata().ok()?;
    if !meta.is_file() || meta.len() > bound {
        return None;
    }
    let mut text = String::new();
    f.take(bound + 1).read_to_string(&mut text).ok()?;
    (text.len() as u64 <= bound).then_some(text)
}

impl Dictionary {
    fn load(root: &Path) -> Option<Self> {
        let pronunciations = read(&root.join("dicts/zi.dict.yaml"), 6 << 20).unwrap_or_default();
        let mut readings: HashMap<char, (&str, u32)> = HashMap::new();
        for line in pronunciations.lines().take(MAX_ROWS) {
            let mut cols = line.split('\t');
            let Some(ch) = cols.next().and_then(one) else {
                continue;
            };
            let Some(py) = cols.next().filter(|x| x.len() <= 32) else {
                continue;
            };
            let weight = cols.next().and_then(|x| x.parse().ok()).unwrap_or(1);
            let best = readings.entry(ch).or_default();
            if weight > best.1 {
                *best = (py, weight);
            }
        }
        let data = read(&root.join("wanxiang_reverse.dict.yaml"), 12 << 20)?;
        let mut rows = Vec::new();
        for line in data.lines() {
            let mut cols = line.split('\t');
            let Some(ch) = cols.next().and_then(one) else {
                continue;
            };
            let Some(code) = cols.next().filter(|x| !x.is_empty() && valid(x)) else {
                continue;
            };
            let (pinyin, frequency) = readings.get(&ch).copied().unwrap_or_default();
            rows.push(Entry {
                text: ch,
                pinyin: pinyin.into(),
                frequency,
                code: code.into(),
            });
            if rows.len() > MAX_ROWS {
                return None;
            }
        }
        rows.sort_unstable_by(|a, b| a.code.cmp(&b.code).then(a.text.cmp(&b.text)));
        rows.dedup_by(|a, b| a.text == b.text && a.code == b.code);
        (!rows.is_empty()).then_some(Self(rows))
    }

    fn prefix(&self, code: &str) -> &[Entry] {
        let start = self.0.partition_point(|e| e.code.as_ref() < code);
        let count = self.0[start..].partition_point(|e| e.code.starts_with(code));
        &self.0[start..start + count]
    }

    fn query(&self, request: Request) -> Option<Response<'_>> {
        let mut code = request.code;
        if !valid(&code) || code.len() + request.ink.len() > LIMIT {
            return None;
        }
        for stroke in request.ink {
            code.push(classify(&stroke)?);
        }
        let mut corrected = false;
        let mut found: Vec<&Entry> = if let Some(ch) = request.character {
            self.0.iter().filter(|e| e.text == ch).collect()
        } else if code.is_empty() {
            Vec::new()
        } else {
            self.prefix(&code).iter().collect()
        };
        if found.is_empty() && code.len() >= 3 && request.character.is_none() {
            // Only suggest one changed stroke when the literal prefix has no matches.
            for (index, original) in code.bytes().enumerate() {
                for &replacement in b"HSPNZ" {
                    if original == replacement {
                        continue;
                    }
                    let mut trial = code.clone().into_bytes();
                    trial[index] = replacement;
                    found.extend(self.prefix(std::str::from_utf8(&trial).ok()?));
                }
            }
            corrected = !found.is_empty();
        }
        let order = |e: &&Entry| {
            (
                e.code.len() != code.len(),
                std::cmp::Reverse(e.frequency),
                e.code.len(),
                e.text,
            )
        };
        if found.len() > 48 {
            found.select_nth_unstable_by_key(48, order);
            found.truncate(48);
        }
        // Keep rare exact matches in the result set without filling the initial
        // row with extension glyphs missing from many Android system fonts.
        found.sort_unstable_by_key(|e| (e.pinyin.is_empty(), order(e)));
        let candidates = found
            .into_iter()
            .map(|e| Candidate {
                text: e.text,
                pinyin: &e.pinyin,
                code: &e.code,
            })
            .collect();
        Some(Response {
            code,
            corrected,
            candidates,
        })
    }
}

// This is a five-direction input aid, not a free-form character recognizer.
fn classify(points: &[[f32; 2]]) -> Option<char> {
    if points.len() > 4096 || points.iter().flatten().any(|x| !x.is_finite()) {
        return None;
    }
    let [x, y] = *points.first()?;
    let [end_x, end_y] = *points.last()?;
    let (dx, dy) = (end_x - x, end_y - y);
    let length = dx.hypot(dy);
    let deviation = points
        .iter()
        .map(|[px, py]| ((px - x) * dy - (py - y) * dx).abs() / length.max(1.0))
        .fold(0.0_f32, f32::max);
    if deviation > 5.0_f32.max(0.24 * length) {
        return Some('Z');
    }
    Some(if length < 5.0 {
        'N'
    } else if dy.abs() < 0.38 * dx.abs() {
        'H'
    } else if dx.abs() < 0.25 * dy.abs() {
        'S'
    } else if dx < 0.0 {
        'P'
    } else {
        'N'
    })
}

#[derive(PartialEq)]
struct Version(
    PathBuf,
    (u64, Option<SystemTime>),
    Option<(u64, Option<SystemTime>)>,
);

fn stamp(file: &Path) -> Option<(u64, Option<SystemTime>)> {
    let meta = file.metadata().ok()?;
    Some((meta.len(), meta.modified().ok()))
}

/// # Safety
/// Both pointers must be valid NUL-terminated UTF-8 strings throughout the call.
/// The returned string belongs to the caller and is released by boxime_string_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_strokes_query(
    rime_root: *const c_char,
    request_json: *const c_char,
) -> *mut c_char {
    static CACHE: Mutex<Option<(Version, Dictionary)>> = Mutex::new(None);
    guard(|| {
        let root = unsafe { path(rime_root) }??;
        let request = unsafe { parse(request_json) }?;
        let version = Version(
            root.clone(),
            stamp(&root.join("wanxiang_reverse.dict.yaml"))?,
            stamp(&root.join("dicts/zi.dict.yaml")),
        );
        let mut cached = CACHE.lock().ok()?;
        if cached.as_ref().is_none_or(|(key, _)| *key != version) {
            *cached = Some((version, Dictionary::load(&root)?));
        }
        json(cached.as_ref()?.1.query(request)?)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_five_strokes_and_rejects_empty_points() {
        assert_eq!(classify(&[[1., 1.], [30., 1.]]), Some('H'));
        assert_eq!(classify(&[[1., 1.], [1., 30.]]), Some('S'));
        assert_eq!(classify(&[[30., 1.], [1., 30.]]), Some('P'));
        assert_eq!(classify(&[[1., 1.]]), Some('N'));
        assert_eq!(classify(&[[1., 1.], [30., 1.], [30., 30.]]), Some('Z'));
        assert_eq!(classify(&[]), None);
    }

    #[test]
    fn bundled_corpus_supplies_prefix_exact_and_reverse_readings() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../app/android/app/src/main/assets/rime");
        let dict = Dictionary::load(&root).unwrap();
        assert!(dict.0.len() > 100_000);
        let results = dict
            .query(Request {
                code: "SZH".into(),
                ink: vec![vec![[0., 0.], [1., 15.]]],
                ..Default::default()
            })
            .unwrap();
        assert_eq!(results.candidates[0].text, '中');
        assert_eq!(results.candidates[0].pinyin, "zhōng");
        assert!(!results.corrected);
        let lookup = dict
            .query(Request {
                character: Some('饕'),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(lookup.candidates[0].pinyin, "tāo");
        assert!(!lookup.candidates[0].code.is_empty());
        assert!(
            dict.query(Request {
                code: "XYZ".into(),
                ..Default::default()
            })
            .is_none()
        );
    }

    #[test]
    fn corrects_one_unknown_stroke_only_when_literal_not_found() {
        let dict = Dictionary(vec![Entry {
            text: '中',
            code: "SZHS".into(),
            frequency: 1,
            pinyin: "zhōng".into(),
        }]);
        let response = dict
            .query(Request {
                code: "SNHS".into(),
                ..Default::default()
            })
            .unwrap();
        assert!(response.corrected);
        assert_eq!(response.candidates[0].code, "SZHS");
    }
}
