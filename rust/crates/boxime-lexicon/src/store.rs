use crate::{
    binary::{MAGIC, WordEntry, text_at},
    pinyin::{self, SYLLABLES, SyllableId},
};
use boxime_core::{BoximeError, BoximeResult};
use memmap2::Mmap;
use smallvec::SmallVec;
use std::{collections::HashMap, fs::File, ops::Range, path::Path, sync::OnceLock};

enum Backing {
    Owned(Vec<u8>),
    Mapped(Mmap),
}
impl Backing {
    fn bytes(&self) -> &[u8] {
        match self {
            Self::Owned(v) => v,
            Self::Mapped(m) => m,
        }
    }
}

struct Index {
    keys: Range<usize>,
    groups: Range<usize>,
    words: Range<usize>,
}

pub struct MmapLexicon {
    data: Backing,
    arena: Range<usize>,
    singles: Range<usize>,
    phrases: Index,
    abbrev: Index,
    t9: Index,
    english: Index,
    char_readings: OnceLock<HashMap<char, SmallVec<[SyllableId; 3]>>>,
}

fn invalid() -> BoximeError {
    BoximeError::InvalidLexicon("corrupt or unsupported BXLEX001".into())
}
fn number(bytes: &[u8]) -> usize {
    u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize
}

struct Reader<'a> {
    bytes: &'a [u8],
    pos: usize,
}
impl Reader<'_> {
    fn take(&mut self, n: usize) -> BoximeResult<Range<usize>> {
        let start = self.pos;
        self.pos = start
            .checked_add(n)
            .filter(|&end| end <= self.bytes.len())
            .ok_or_else(invalid)?;
        Ok(start..self.pos)
    }
    fn block(&mut self) -> BoximeResult<Range<usize>> {
        let len = self.take(4)?;
        let n = number(&self.bytes[len]);
        let block = self.take(n)?;
        self.take((4 - n % 4) % 4)?;
        Ok(block)
    }
    fn index(&mut self, arena: &[u8], phrase: bool) -> BoximeResult<Index> {
        let index = Index {
            keys: self.block()?,
            groups: self.block()?,
            words: self.block()?,
        };
        if index.groups.is_empty()
            || index.groups.len() % 8 != 0
            || index.words.len() % 8 != 0
            || (self.bytes[index.words.clone()].as_ptr() as usize) % 4 != 0
        {
            return Err(invalid());
        }
        let view = index.view(self.bytes);
        if view.pair(0) != (0, 0) || view.pair(view.len()) != (view.keys.len(), view.words.len()) {
            return Err(invalid());
        }
        for i in 0..view.len() {
            let (a, b) = view.pair(i);
            let (c, d) = view.pair(i + 1);
            if a >= c
                || b >= d
                || c > view.keys.len()
                || d > view.words.len()
                || (phrase && (c - a) % 2 != 0)
                || (i > 0 && view.key(i - 1) >= view.key(i))
            {
                return Err(invalid());
            }
        }
        for &entry in view.words {
            if !entry.weight.is_finite()
                || entry.weight < 0.0
                || text_at(arena, entry).is_none_or(str::is_empty)
            {
                return Err(invalid());
            }
        }
        Ok(index)
    }
}

#[derive(Clone, Copy)]
struct View<'a> {
    keys: &'a [u8],
    groups: &'a [u8],
    words: &'a [WordEntry],
}

impl Index {
    fn view<'a>(&self, bytes: &'a [u8]) -> View<'a> {
        // SAFETY: Reader checks alignment, stride and little-endian host before
        // constructing views. repr(C) u32 + f32 admits every bit pattern.
        let words = unsafe { bytes[self.words.clone()].align_to::<WordEntry>().1 };
        View {
            keys: &bytes[self.keys.clone()],
            groups: &bytes[self.groups.clone()],
            words,
        }
    }
}

impl<'a> View<'a> {
    fn len(self) -> usize {
        self.groups.len() / 8 - 1
    }
    fn pair(self, i: usize) -> (usize, usize) {
        let bytes = &self.groups[i * 8..];
        (number(bytes), number(&bytes[4..]))
    }
    fn key(self, i: usize) -> &'a [u8] {
        &self.keys[self.pair(i).0..self.pair(i + 1).0]
    }
    fn postings(self, lo: usize, hi: usize, limit: usize) -> &'a [WordEntry] {
        let start = self.pair(lo).1;
        &self.words[start..self.pair(hi).1.min(start.saturating_add(limit))]
    }
    fn lower(self, mut lo: usize, mut hi: usize, before: impl Fn(&[u8]) -> bool) -> usize {
        while lo < hi {
            let mid = lo + (hi - lo) / 2;
            if before(self.key(mid)) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        lo
    }
    fn find(self, key: &[u8], prefix: bool, limit: usize) -> &'a [WordEntry] {
        let i = self.lower(0, self.len(), |k| k < key);
        if i == self.len() {
            return &[];
        }
        if prefix {
            let end = self.lower(i, self.len(), |k| k.starts_with(key));
            self.postings(i, end, limit)
        } else if self.key(i) == key {
            self.postings(i, i + 1, limit)
        } else {
            &[]
        }
    }
}

/// A range of sorted keys sharing one syllable prefix. Failed transitions
/// prune whole subtrees before the decoder generates longer segmentations.
#[derive(Clone, Copy)]
pub struct PhraseCursor<'a> {
    view: View<'a>,
    lo: usize,
    hi: usize,
    depth: usize,
}
impl<'a> PhraseCursor<'a> {
    pub fn advance(self, id: SyllableId) -> Option<Self> {
        let next = |key: &[u8]| {
            key.get(self.depth..self.depth + 2)
                .map(|b| u16::from_be_bytes([b[0], b[1]]))
        };
        let lo = self.view.lower(self.lo, self.hi, |k| next(k) < Some(id));
        if lo == self.hi || next(self.view.key(lo)) != Some(id) {
            return None;
        }
        let hi = self.view.lower(lo + 1, self.hi, |k| next(k) == Some(id));
        Some(Self {
            lo,
            hi,
            depth: self.depth + 2,
            ..self
        })
    }
    pub fn entries(self, limit: usize) -> &'a [WordEntry] {
        if self.lo < self.hi && self.view.key(self.lo).len() == self.depth {
            self.view.postings(self.lo, self.lo + 1, limit)
        } else {
            &[]
        }
    }
    pub fn can_extend(self) -> bool {
        self.lo < self.hi && self.view.key(self.hi - 1).len() > self.depth
    }
}

impl MmapLexicon {
    /// The dictionary must remain immutable while mapped. Deploy updates by rename.
    pub fn open(path: impl AsRef<Path>) -> BoximeResult<Self> {
        Self::open_file(&File::open(path)?)
    }
    /// The caller keeps this file immutable while a mapping is in use.
    pub fn open_file(file: &File) -> BoximeResult<Self> {
        // SAFETY: the lexicon is a read-only asset with the lifetime contract above.
        Self::parse(Backing::Mapped(unsafe { Mmap::map(file)? }))
    }
    pub fn from_bytes(bytes: Vec<u8>) -> BoximeResult<Self> {
        Self::parse(Backing::Owned(bytes))
    }
    fn parse(data: Backing) -> BoximeResult<Self> {
        let bytes = data.bytes();
        if !cfg!(target_endian = "little") || !bytes.starts_with(MAGIC) {
            return Err(invalid());
        }
        let mut r = Reader {
            bytes,
            pos: MAGIC.len(),
        };
        let arena = r.block()?;
        let strings = &bytes[arena.clone()];
        let singles = r.take(SYLLABLES.len() * 8)?;
        let phrases = r.index(strings, true)?;
        for pair in bytes[singles.clone()].as_chunks::<8>().0 {
            let end = number(&pair[4..]);
            if number(pair) > end || end > phrases.words.len() / 8 {
                return Err(invalid());
            }
        }
        let abbrev = r.index(strings, false)?;
        let t9 = r.index(strings, false)?;
        let english = r.index(strings, false)?;
        if r.pos != bytes.len() {
            return Err(invalid());
        }
        Ok(Self {
            data,
            arena,
            singles,
            phrases,
            abbrev,
            t9,
            english,
            char_readings: OnceLock::new(),
        })
    }
    pub fn text(&self, entry: &WordEntry) -> &str {
        text_at(&self.data.bytes()[self.arena.clone()], *entry).unwrap_or_default()
    }
    pub fn syllable_id(&self, s: &str) -> Option<SyllableId> {
        pinyin::syllable_id(s)
    }
    pub fn t9_syllables(&self, s: &str) -> &[SyllableId] {
        pinyin::t9_syllables(s)
    }
    pub fn phrase_cursor(&self) -> PhraseCursor<'_> {
        let view = self.phrases.view(self.data.bytes());
        PhraseCursor {
            view,
            lo: 0,
            hi: view.len(),
            depth: 0,
        }
    }
    pub fn lookup_exact_syllables(&self, ids: &[SyllableId], limit: usize) -> &[WordEntry] {
        let mut cursor = self.phrase_cursor();
        for &id in ids {
            let Some(next) = cursor.advance(id) else {
                return &[];
            };
            cursor = next;
        }
        cursor.entries(limit)
    }
    pub fn lookup_abbrev(&self, key: &[u8], limit: usize) -> &[WordEntry] {
        self.abbrev.view(self.data.bytes()).find(key, false, limit)
    }
    pub fn lookup_t9_abbrev(&self, key: &[u8], limit: usize) -> &[WordEntry] {
        self.t9.view(self.data.bytes()).find(key, false, limit)
    }
    pub fn lookup_single_chars(&self, id: SyllableId, offset: usize, limit: usize) -> &[WordEntry] {
        let bytes = self.data.bytes();
        let i = id as usize * 8;
        let Some(pair) = bytes[self.singles.clone()].get(i..i + 8) else {
            return &[];
        };
        let end = number(&pair[4..]);
        let start = number(pair).saturating_add(offset).min(end);
        &self.phrases.view(bytes).words[start..start.saturating_add(limit).min(end)]
    }
    pub fn lookup_english_prefix(&self, prefix: &str, limit: usize) -> &[WordEntry] {
        self.english.view(self.data.bytes()).find(
            prefix.to_ascii_lowercase().as_bytes(),
            true,
            limit,
        )
    }

    /// Visit complete English and mixed codes that start at the current key.
    /// Narrow the mapped range in place so a long word in the middle of a
    /// sentence needs neither substring allocations nor a separate trie.
    pub fn visit_english_codes<'a>(
        &'a self,
        input: &str,
        limit_per_code: usize,
        mut visit: impl FnMut(usize, &'a [WordEntry]),
    ) {
        let view = self.english.view(self.data.bytes());
        let (mut lo, mut hi) = (0, view.len());
        for (offset, byte) in input.bytes().enumerate() {
            if !byte.is_ascii() || lo == hi {
                break;
            }
            let wanted = byte.to_ascii_lowercase();
            lo = view.lower(lo, hi, |key| key[offset] < wanted);
            if lo == hi || view.key(lo)[offset] != wanted {
                break;
            }
            hi = view.lower(lo + 1, hi, |key| key[offset] == wanted);
            // A shorter exact match is first in lexicographic order. Removing
            // it guarantees that every remaining key has the next byte.
            if view.key(lo).len() == offset + 1 {
                visit(offset + 1, view.postings(lo, lo + 1, limit_per_code));
                lo += 1;
            }
        }
    }

    /// Lazily indexes single-character readings from the mapped single-char table so
    /// T9 abbreviation candidates (e.g. `45` -> "后来") can display real pinyin initials (`h'l`).
    pub fn char_initial_for_t9(&self, ch: char, digit: u8) -> Option<char> {
        let map = self.char_readings.get_or_init(|| {
            let mut m: HashMap<char, SmallVec<[SyllableId; 3]>> = HashMap::new();
            for id in 0..SYLLABLES.len() {
                for entry in self.lookup_single_chars(id as SyllableId, 0, usize::MAX) {
                    let mut chars = self.text(entry).chars();
                    if let (Some(c), None) = (chars.next(), chars.next()) {
                        let list = m.entry(c).or_default();
                        if !list.contains(&(id as SyllableId)) && list.len() < 4 {
                            list.push(id as SyllableId);
                        }
                    }
                }
            }
            m
        });
        let (lo, hi) = match digit {
            b'2' => (b'a', b'c'),
            b'3' => (b'd', b'f'),
            b'4' => (b'g', b'i'),
            b'5' => (b'j', b'l'),
            b'6' => (b'm', b'o'),
            b'7' => (b'p', b's'),
            b'8' => (b't', b'v'),
            b'9' => (b'w', b'z'),
            _ => return None,
        };
        let ids = map.get(&ch)?;
        for &id in ids {
            let b = SYLLABLES[id as usize].as_bytes()[0];
            if (lo..=hi).contains(&b) {
                return Some(b as char);
            }
        }
        None
    }
}
