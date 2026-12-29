//! BXLEX001: magic, arena length + arena, single-character ranges, then
//! phrase, initial, T9-initial and English indexes. Each index stores three
//! length-prefixed blocks: concatenated keys, (key offset, posting start)
//! pairs with a final sentinel, and postings. All lengths/offsets are LE u32.
//! Phrase keys use big-endian ID bytes so byte ordering is syllable ordering.
use crate::pinyin::{SYLLABLES, SyllableId, syllable_id, syllable_to_t9};
use boxime_core::{BoximeError, BoximeResult};
use smallvec::SmallVec;
use std::path::Path;

pub const MAGIC: &[u8; 8] = b"BXLEX001";
type Key = SmallVec<[u8; 16]>;

/// Arena references stay valid for the lifetime of the originating lexicon.
#[derive(Clone, Copy, Debug, PartialEq)]
#[repr(C)]
pub struct WordEntry {
    pub(crate) offset: u32,
    pub weight: f32,
}

struct Row {
    key: Key,
    entry: WordEntry,
}

#[derive(Default)]
pub struct LexiconBuilder {
    arena: Vec<u8>,
    phrases: Vec<Row>,
    abbreviations: Vec<Row>,
    english: Vec<Row>,
}

fn size(n: usize) -> BoximeResult<u32> {
    n.try_into()
        .map_err(|_| BoximeError::InvalidLexicon("v1 section exceeds 4 GiB".into()))
}

impl LexiconBuilder {
    pub fn new() -> Self {
        Self::default()
    }

    fn word(&mut self, text: &str, weight: f32) -> BoximeResult<WordEntry> {
        if text.is_empty() || !weight.is_finite() || weight < 0.0 {
            return Err(BoximeError::InvalidArgument(
                "empty word or invalid weight".into(),
            ));
        }
        let offset = size(self.arena.len())?;
        self.arena.extend(size(text.len())?.to_le_bytes());
        self.arena.extend(text.as_bytes());
        Ok(WordEntry { offset, weight })
    }

    pub fn add_pinyin(&mut self, text: &str, code: &str, weight: f32) -> BoximeResult<()> {
        let mut key = Key::new();
        for s in code
            .split(|c: char| c.is_whitespace() || c == '\'')
            .filter(|s| !s.is_empty())
        {
            let id = syllable_id(s)
                .ok_or_else(|| BoximeError::InvalidArgument(format!("invalid syllable {s}")))?;
            key.extend(id.to_be_bytes());
        }
        if key.is_empty() {
            return Err(BoximeError::InvalidArgument("empty pinyin".into()));
        }
        let entry = self.word(text, weight)?;
        self.phrases.push(Row { key, entry });
        Ok(())
    }

    pub fn add_abbrev(&mut self, text: &str, initials: &str, weight: f32) -> BoximeResult<()> {
        if initials.is_empty() || !initials.bytes().all(|b| b.is_ascii_alphabetic()) {
            return Err(BoximeError::InvalidArgument("invalid initials".into()));
        }
        let entry = self.word(text, weight)?;
        self.abbreviations.push(Row {
            key: Key::from_slice(initials.to_ascii_lowercase().as_bytes()),
            entry,
        });
        Ok(())
    }

    pub fn add_english(&mut self, text: &str, weight: f32) -> BoximeResult<()> {
        self.add_english_code(text, text, weight)
    }

    pub fn add_english_code(&mut self, text: &str, code: &str, weight: f32) -> BoximeResult<()> {
        if code.is_empty() {
            return Err(BoximeError::InvalidArgument("empty English key".into()));
        }
        let entry = self.word(text, weight)?;
        self.english.push(Row {
            key: Key::from_slice(code.to_ascii_lowercase().as_bytes()),
            entry,
        });
        Ok(())
    }

    pub fn build(mut self) -> BoximeResult<Vec<u8>> {
        let mut bytes = MAGIC.to_vec();
        block(&mut bytes, &self.arena)?;
        let singles = bytes.len();
        bytes.resize(singles + SYLLABLES.len() * 8, 0);
        index(&mut bytes, &mut self.phrases, &self.arena, Some(singles))?;
        // Reuse rows and arena references instead of copying phrase text into both indexes.
        for row in &mut self.phrases {
            for i in 0..row.key.len() / 2 {
                let id = SyllableId::from_be_bytes([row.key[2 * i], row.key[2 * i + 1]]);
                row.key[i] = SYLLABLES[id as usize].as_bytes()[0];
            }
            row.key.truncate(row.key.len() / 2);
        }
        self.phrases.append(&mut self.abbreviations);
        index(&mut bytes, &mut self.phrases, &self.arena, None)?;
        for row in &mut self.phrases {
            let digits = syllable_to_t9(std::str::from_utf8(&row.key).unwrap());
            row.key.copy_from_slice(digits.as_bytes());
        }
        index(&mut bytes, &mut self.phrases, &self.arena, None)?;
        index(&mut bytes, &mut self.english, &self.arena, None)?;
        Ok(bytes)
    }

    pub fn write(self, path: impl AsRef<Path>) -> BoximeResult<()> {
        Ok(std::fs::write(path, self.build()?)?)
    }
}

fn block(out: &mut Vec<u8>, bytes: &[u8]) -> BoximeResult<()> {
    out.extend(size(bytes.len())?.to_le_bytes());
    out.extend(bytes);
    out.resize(out.len().next_multiple_of(4), 0);
    Ok(())
}

pub(crate) fn text_at(arena: &[u8], entry: WordEntry) -> Option<&str> {
    let s = arena.get(entry.offset as usize..)?;
    let len = u32::from_le_bytes(s.get(..4)?.try_into().ok()?) as usize;
    std::str::from_utf8(s[4..].get(..len)?).ok()
}

fn index(
    out: &mut Vec<u8>,
    rows: &mut Vec<Row>,
    arena: &[u8],
    singles: Option<usize>,
) -> BoximeResult<()> {
    let text = |r: &Row| text_at(arena, r.entry).unwrap();
    rows.sort_unstable_by(|a, b| {
        a.key
            .cmp(&b.key)
            .then_with(|| text(a).cmp(text(b)))
            .then_with(|| b.entry.weight.total_cmp(&a.entry.weight))
    });
    // Keep the highest weight across tone variants and overlapping dictionaries.
    rows.dedup_by(|a, b| a.key == b.key && text(a) == text(b));
    let mut keys = Vec::new();
    let mut groups = Vec::new();
    let mut entries = Vec::with_capacity(rows.len() * 8);
    for group in rows.chunk_by_mut(|a, b| a.key == b.key) {
        groups.extend(size(keys.len())?.to_le_bytes());
        groups.extend(size(entries.len() / 8)?.to_le_bytes());
        let key = &group[0].key;
        keys.extend_from_slice(key);
        let single = singles
            .filter(|_| key.len() == 2)
            .map(|start| start + u16::from_be_bytes([key[0], key[1]]) as usize * 8);
        group.sort_unstable_by(|a, b| {
            let is_char = |r: &Row| single.is_some() && text(r).chars().nth(1).is_none();
            is_char(b)
                .cmp(&is_char(a))
                .then_with(|| b.entry.weight.total_cmp(&a.entry.weight))
                .then_with(|| text(a).cmp(text(b)))
        });
        if let Some(start) = single {
            let n = group.partition_point(|r| text(r).chars().nth(1).is_none());
            out[start..start + 4].copy_from_slice(&size(entries.len() / 8)?.to_le_bytes());
            out[start + 4..start + 8].copy_from_slice(&size(entries.len() / 8 + n)?.to_le_bytes());
        }
        for row in group {
            entries.extend(row.entry.offset.to_le_bytes());
            entries.extend(row.entry.weight.to_le_bytes());
        }
    }
    groups.extend(size(keys.len())?.to_le_bytes());
    groups.extend(size(entries.len() / 8)?.to_le_bytes());
    block(out, &keys)?;
    block(out, &groups)?;
    block(out, &entries)
}
