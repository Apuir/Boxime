//! Streaming reader for the tab-separated payload of Rime dictionaries.
use crate::{LexiconBuilder, pinyin::normalize_pinyin_syllable};
use boxime_core::{BoximeError, BoximeResult};
use std::{
    fs::{self, File},
    io::{BufRead, BufReader},
    path::Path,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dictionary {
    Pinyin,
    Abbrev,
    English,
    Mixed,
}

impl Dictionary {
    fn for_path(path: &Path) -> Self {
        match path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or_default()
            .trim_end_matches(".dict.yaml")
        {
            "en" | "english" | "wanxiang_english" => Self::English,
            "cn&en" | "mixed" => Self::Mixed,
            name if name.contains("abbrev") => Self::Abbrev,
            _ => Self::Pinyin,
        }
    }
}

pub fn parse_dict(
    reader: impl BufRead,
    kind: Dictionary,
    builder: &mut LexiconBuilder,
) -> BoximeResult<usize> {
    let mut header = true;
    let mut count = 0;
    for line in reader.lines() {
        let line = line?;
        let line = line.trim_start_matches('\u{feff}').trim();
        if header {
            if line == "..." {
                header = false;
            }
            continue;
        }
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut fields = line.split('\t').map(str::trim);
        let word = fields.next().unwrap();
        let Some(code) = fields.next().filter(|s| !s.is_empty()) else {
            continue;
        };
        let weight = fields
            .next()
            .and_then(|s| s.trim_end_matches('%').parse::<f32>().ok())
            .unwrap_or(1.0);
        let result = match kind {
            Dictionary::Pinyin => builder.add_pinyin(word, code, weight),
            Dictionary::English => builder.add_english_code(word, code, weight),
            Dictionary::Abbrev => builder.add_abbrev(word, code, weight),
            Dictionary::Mixed => {
                let mut key = String::new();
                for part in code.split(['\'', ' ']) {
                    let normalized = normalize_pinyin_syllable(part);
                    key.push_str(if normalized.is_empty() {
                        part
                    } else {
                        &normalized
                    });
                }
                builder.add_english_code(word, &key, weight)
            }
        };
        match result {
            Ok(()) => count += 1,
            // Extension dictionaries may contain non-Mandarin and auxiliary codes.
            Err(BoximeError::InvalidArgument(_)) => continue,
            Err(e) => return Err(e),
        }
    }
    if header {
        return Err(BoximeError::InvalidLexicon(
            "missing Rime header terminator".into(),
        ));
    }
    Ok(count)
}

impl LexiconBuilder {
    pub fn load_file(&mut self, path: impl AsRef<Path>) -> BoximeResult<usize> {
        let path = path.as_ref();
        parse_dict(
            BufReader::new(File::open(path)?),
            Dictionary::for_path(path),
            self,
        )
    }

    pub fn load_dir(&mut self, dir: impl AsRef<Path>) -> BoximeResult<usize> {
        let dir = dir.as_ref();
        let dicts = dir.join("dicts");
        let mut files = Vec::new();
        for entry in fs::read_dir(if dicts.is_dir() { &dicts } else { dir })? {
            let path = entry?.path();
            if path.is_file() && path.to_string_lossy().ends_with(".dict.yaml") {
                files.push(path);
            }
        }
        files.sort();
        files
            .into_iter()
            .try_fold(0, |n, path| Ok(n + self.load_file(path)?))
    }
}
