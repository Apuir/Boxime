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
        self.load_schema_dir(dir, None)
    }

    /// Loads dictionaries for a specific Rime schema (`<schema_id>.schema.yaml` ->
    /// `translator/dictionary` + non-reverse `schema/dependencies` -> `import_tables`),
    /// or all non-reverse `*.dict.yaml` files in `dir` when `schema_id` is `None`.
    pub fn load_schema_dir(
        &mut self,
        dir: impl AsRef<Path>,
        schema_id: Option<&str>,
    ) -> BoximeResult<usize> {
        let dir = dir.as_ref();
        let mut files = Vec::new();
        if let Some(sid) = schema_id.filter(|s| !s.is_empty()) {
            let mut visited = std::collections::HashSet::new();
            let mut schema_queue = vec![sid.to_string()];
            let mut seen_schemas = std::collections::HashSet::new();
            while let Some(cur_sid) = schema_queue.pop() {
                if !seen_schemas.insert(cur_sid.clone()) {
                    continue;
                }
                let schema_path = dir.join(format!("{cur_sid}.schema.yaml"));
                if !schema_path.is_file() {
                    continue;
                }
                if let Some(dict_name) = parse_schema_dictionary(&schema_path) {
                    collect_import_tables(dir, &dict_name, &mut visited, &mut files);
                }
                for dep in parse_schema_dependencies(&schema_path) {
                    if !dep.contains("reverse") {
                        schema_queue.push(dep);
                    }
                }
            }
        }
        if files.is_empty() {
            collect_all_dicts(dir, 0, &mut files)?;
            files.sort();
        }
        let mut seen_paths: std::collections::HashSet<_> = files.iter().cloned().collect();
        let custom_dict = dir.join("custom_phrase.dict.yaml");
        if custom_dict.is_file() && seen_paths.insert(custom_dict.clone()) {
            files.push(custom_dict);
        }
        let mut total = files.into_iter().try_fold(0, |n, path| {
            Ok::<usize, BoximeError>(n + self.load_file(path)?)
        })?;
        let custom_phrase = dir.join("custom_phrase.txt");
        if custom_phrase.is_file() {
            total += self.load_custom_phrase(&custom_phrase)?;
        }
        Ok(total + self.load_packs(dir)?)
    }

    /// Loads optional Rime `custom_phrase.txt` (`word\tcode\tweight`).
    pub fn load_custom_phrase(&mut self, path: impl AsRef<Path>) -> BoximeResult<usize> {
        let mut count = 0;
        for line in BufReader::new(File::open(path)?).lines() {
            let line = line?;
            let line = line.trim_start_matches('\u{feff}').trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let mut fields = line.split('\t').map(str::trim);
            let Some(word) = fields.next().filter(|s| !s.is_empty()) else {
                continue;
            };
            let Some(code) = fields.next().filter(|s| !s.is_empty()) else {
                continue;
            };
            let weight = fields
                .next()
                .and_then(|s| s.parse::<f32>().ok())
                .unwrap_or(1000.0);
            if self.add_pinyin(word, code, weight).is_ok() {
                count += 1;
            }
        }
        Ok(count)
    }
}

fn collect_all_dicts(
    root: &Path,
    depth: usize,
    out: &mut Vec<std::path::PathBuf>,
) -> BoximeResult<()> {
    if depth > 3 {
        return Ok(());
    }
    for entry in fs::read_dir(root)? {
        let path = entry?.path();
        let name = path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or_default();
        if name.starts_with('.') || name == "build" || name == "sync" {
            continue;
        }
        if path.is_dir() {
            collect_all_dicts(&path, depth + 1, out)?;
        } else if path.is_file() && name.ends_with(".dict.yaml") && !name.contains("reverse") {
            out.push(path);
        }
    }
    Ok(())
}

fn parse_schema_dependencies(schema_path: &Path) -> Vec<String> {
    let Ok(file) = File::open(schema_path) else {
        return Vec::new();
    };
    let mut in_schema = false;
    let mut in_deps = false;
    let mut deps = Vec::new();
    for line in BufReader::new(file).lines().map_while(Result::ok) {
        let stripped = line.split('#').next().unwrap_or("").trim_end();
        if stripped.trim().is_empty() {
            continue;
        }
        if !stripped.starts_with(' ') && !stripped.starts_with('\t') {
            in_schema = stripped.trim() == "schema:";
            in_deps = false;
            continue;
        }
        if !in_schema {
            continue;
        }
        let trimmed = stripped.trim();
        if trimmed == "dependencies:" {
            in_deps = true;
            continue;
        }
        if in_deps {
            if let Some(item) = trimmed.strip_prefix('-') {
                let dep = item.trim().trim_matches(|c| c == '"' || c == '\'');
                if !dep.is_empty() {
                    deps.push(dep.to_string());
                }
            } else {
                in_deps = false;
            }
        }
    }
    deps
}

fn parse_schema_dictionary(schema_path: &Path) -> Option<String> {
    let file = File::open(schema_path).ok()?;
    let mut in_translator = false;
    for line in BufReader::new(file).lines().map_while(Result::ok) {
        let stripped = line.split('#').next().unwrap_or("").trim_end();
        if stripped.trim().is_empty() {
            continue;
        }
        if !stripped.starts_with(' ') && !stripped.starts_with('\t') {
            in_translator = stripped.trim() == "translator:";
            continue;
        }
        if in_translator {
            let t = stripped.trim();
            if let Some(rest) = t.strip_prefix("dictionary:") {
                let name = rest.trim().trim_matches(|c| c == '"' || c == '\'');
                if !name.is_empty() {
                    return Some(name.to_string());
                }
            }
        }
    }
    None
}

fn collect_import_tables(
    root: &Path,
    dict_name: &str,
    visited: &mut std::collections::HashSet<String>,
    out: &mut Vec<std::path::PathBuf>,
) {
    if !visited.insert(dict_name.to_string()) {
        return;
    }
    let rel = format!("{dict_name}.dict.yaml");
    let direct = root.join(&rel);
    let path = if direct.is_file() {
        direct
    } else {
        let in_dicts = root.join("dicts").join(&rel);
        if in_dicts.is_file() {
            in_dicts
        } else {
            return;
        }
    };
    let mut imports = Vec::new();
    if let Ok(file) = File::open(&path) {
        let mut in_imports = false;
        for line in BufReader::new(file).lines().map_while(Result::ok) {
            let trimmed = line.trim();
            if trimmed == "..." {
                break;
            }
            if trimmed == "import_tables:" {
                in_imports = true;
                continue;
            }
            if in_imports {
                if let Some(item) = trimmed.strip_prefix('-') {
                    let table = item
                        .split('#')
                        .next()
                        .unwrap_or("")
                        .trim()
                        .trim_matches(|c| c == '"' || c == '\'');
                    if !table.is_empty() {
                        imports.push(table.to_string());
                    }
                } else if !trimmed.is_empty() && !trimmed.starts_with('#') {
                    in_imports = false;
                }
            }
        }
    }
    out.push(path);
    for child in imports {
        collect_import_tables(root, &child, visited, out);
    }
}
