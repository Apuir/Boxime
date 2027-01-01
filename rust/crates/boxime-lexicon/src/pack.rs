//! Optional, independently removable term packs. Compile into the existing
//! indexes so neither the wire format nor the keystroke path needs a file list.
use crate::LexiconBuilder;
use boxime_core::{BoximeError, BoximeResult};
use std::{
    fs::{self, File},
    io::{BufRead, BufReader},
    path::Path,
};

pub const MAX_LITERAL_CODE: usize = 48;

pub fn literal_symbol(b: u8) -> bool {
    b.is_ascii_digit() || matches!(b, b'-' | b'+' | b'.' | b'_' | b'#')
}

impl LexiconBuilder {
    pub(crate) fn load_packs(&mut self, root: &Path) -> BoximeResult<usize> {
        let mut files = Vec::new();
        for entry in fs::read_dir(root)? {
            let entry = entry?;
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            if !name.starts_with('.')
                && name.to_ascii_lowercase().ends_with(".boxime.tsv")
                && entry.file_type()?.is_file()
            {
                files.push(entry.path());
            }
        }
        files.sort();
        files
            .into_iter()
            .try_fold(0, |n, path| Ok(n + self.load_pack(&path)?))
    }

    fn load_pack(&mut self, path: &Path) -> BoximeResult<usize> {
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        let file = File::open(path)?;
        if file.metadata()?.len() > 8 * 1024 * 1024 {
            return Err(BoximeError::InvalidLexicon(format!(
                "{name} 超过 8 MiB，请拆分词包"
            )));
        }
        let mut count = 0;
        for (idx, line) in BufReader::new(file).lines().enumerate() {
            let line = line?;
            let line = line.trim_start_matches('\u{feff}').trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let invalid = || {
                BoximeError::InvalidLexicon(format!(
                    "{name} 第 {} 行格式错误，请检查词条、编码和词频",
                    idx + 1
                ))
            };
            let mut fields = line.split('\t').map(str::trim);
            let word = fields.next().ok_or_else(invalid)?;
            let code = fields.next().ok_or_else(invalid)?;
            let weight = fields
                .next()
                .unwrap_or("1000")
                .parse::<u32>()
                .map_err(|_| invalid())?;
            if fields.next().is_some()
                || word.is_empty()
                || word.len() > 192
                || word.chars().any(char::is_control)
                || code.is_empty()
                || code.len() > 96
                || !(1..=10_000_000).contains(&weight)
            {
                return Err(invalid());
            }
            if word.bytes().any(|b| b.is_ascii_alphanumeric()) {
                let key = code.replace([' ', '\''], "");
                if !(2..=MAX_LITERAL_CODE).contains(&key.len())
                    || !key
                        .bytes()
                        .all(|b| b.is_ascii_alphabetic() || literal_symbol(b))
                    || (word.is_ascii()
                        && (!word.replace(' ', "").eq_ignore_ascii_case(&key)
                            || (key.len() == 2 && word.bytes().any(|b| b.is_ascii_lowercase()))))
                {
                    return Err(invalid());
                }
                self.add_english_code(word, &key, weight as f32)?;
            } else {
                let n = code.split([' ', '\'']).filter(|s| !s.is_empty()).count();
                if !(1..=8).contains(&n) {
                    return Err(invalid());
                }
                self.add_pinyin(word, code, weight as f32)
                    .map_err(|_| invalid())?;
            }
            count += 1;
        }
        if count == 0 {
            return Err(BoximeError::InvalidLexicon(format!("{name} 没有词条")));
        }
        Ok(count)
    }
}
