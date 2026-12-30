use rustc_hash::FxHashMap;
use std::{
    fs::{self, File},
    io::{BufRead, BufReader},
    path::Path,
};

/// Fast O(1) Chinese-word -> emoji lookup table powering optional candidate-bar
/// emoji suggestions, overlaid with any user-provided OpenCC text tables inside
/// `<rimeDir>/opencc/`.
pub struct EmojiMap {
    entries: FxHashMap<String, Vec<String>>,
}

const BUILTIN_TABLE: &str = include_str!("emoji_data.txt");

impl Default for EmojiMap {
    fn default() -> Self {
        Self::builtin()
    }
}

impl EmojiMap {
    pub fn builtin() -> Self {
        let mut map = Self {
            entries: FxHashMap::with_capacity_and_hasher(1024, Default::default()),
        };
        map.parse_tsv(BUILTIN_TABLE.as_bytes());
        map
    }

    /// Loads built-in defaults overlaid with an optional OpenCC TSV file OR an
    /// `opencc/` directory (recursively scanning `*emoji*.txt` up to depth 3).
    pub fn load_with_opencc(path: Option<&Path>) -> Self {
        let mut map = Self::builtin();
        let Some(p) = path else {
            return map;
        };
        if p.is_file() {
            map.overlay_file(p);
        } else if p.is_dir() {
            map.overlay_dir(p, 0);
        }
        map
    }

    fn overlay_dir(&mut self, dir: &Path, depth: usize) {
        if depth > 3 {
            return;
        }
        let Ok(read) = fs::read_dir(dir) else {
            return;
        };
        let mut paths: Vec<_> = read.flatten().map(|e| e.path()).collect();
        paths.sort();
        for p in paths {
            let name = p
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or_default()
                .to_ascii_lowercase();
            if name.starts_with('.') {
                continue;
            }
            if p.is_dir() {
                self.overlay_dir(&p, depth + 1);
            } else if p.is_file() && name.ends_with(".txt") && name.contains("emoji") {
                self.overlay_file(&p);
            }
        }
    }

    fn overlay_file(&mut self, path: &Path) {
        if let Ok(file) = File::open(path) {
            self.parse_tsv(BufReader::new(file));
        }
    }

    fn parse_tsv(&mut self, reader: impl BufRead) {
        for line in reader.lines().map_while(Result::ok) {
            let line = line.trim_start_matches('\u{feff}').trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let Some((key, vals)) = line.split_once('\t') else {
                continue;
            };
            let key = key.trim();
            if key.is_empty() {
                continue;
            }
            let mut emojis: Vec<String> = Vec::new();
            for token in vals.split_whitespace() {
                if token != key && !token.is_ascii() {
                    if !emojis.iter().any(|e| e == token) {
                        emojis.push(token.to_string());
                    }
                    if emojis.len() >= 4 {
                        break;
                    }
                }
            }
            if !emojis.is_empty() {
                self.entries.insert(key.to_string(), emojis);
            }
        }
    }

    #[inline]
    pub fn lookup(&self, word: &str) -> Option<&[String]> {
        self.entries.get(word).map(Vec::as_slice)
    }
}
