use crate::{
    binary::{MAGIC, WordEntry, text_at},
    pinyin::{self, SYLLABLES, SyllableId},
};
use boxime_core::{BoximeError, BoximeResult};
use memmap2::Mmap;
use smallvec::SmallVec;
use std::{collections::HashMap, fs::File, ops::Range, path::Path};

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
    phrase_bounds: Vec<u32>,
    abbrev: Index,
    t9: Index,
    english: Index,
    char_readings: HashMap<char, SmallVec<[SyllableId; 4]>>,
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
    // The lattice restarts at the root for each reachable key. Index the two
    // widest levels once, keeping the mapped BXLEX001 postings as the only copy.
    fn phrase_bounds(self) -> BoximeResult<Vec<u32>> {
        let n = SYLLABLES.len();
        if self.len() < n {
            return Ok(Vec::new());
        }
        // Slot zero in each row is the standalone syllable. The next row's
        // first boundary doubles as the end of the preceding row.
        let mut bounds = Vec::with_capacity(n * (n + 1) + 1);
        for i in 0..self.len() {
            let key = self.key(i);
            let first = u16::from_be_bytes([key[0], key[1]]) as usize;
            let second = if key.len() == 2 {
                0
            } else {
                u16::from_be_bytes([key[2], key[3]]) as usize + 1
            };
            if first >= n || second > n {
                return Err(invalid());
            }
            bounds.resize(first * (n + 1) + second + 1, i as u32);
        }
        bounds.resize(n * (n + 1) + 1, self.len() as u32);
        Ok(bounds)
    }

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
    bounds: &'a [u32],
    lo: usize,
    hi: usize,
    depth: usize,
}
impl<'a> PhraseCursor<'a> {
    pub fn advance(self, id: SyllableId) -> Option<Self> {
        if !self.bounds.is_empty() {
            let id = id as usize;
            let range = if self.depth == 0 {
                let stride = SYLLABLES.len() + 1;
                id * stride..=(id + 1) * stride
            } else {
                id + 1..=id + 2
            };
            let row = self.bounds.get(range)?;
            let lo = row[0] as usize;
            let hi = row[row.len() - 1] as usize;
            return (lo < hi).then_some(Self {
                lo,
                hi,
                bounds: if self.depth == 0 { row } else { &[] },
                depth: self.depth + 2,
                ..self
            });
        }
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
        let lexicon = Self::parse(Backing::Mapped(unsafe { Mmap::map(file)? }))?;
        #[cfg(any(target_os = "android", target_os = "linux"))]
        if let Backing::Mapped(map) = &lexicon.data {
            // Validation touches the entire file. Drop those resident pages
            // before publishing the lexicon, keeping the file cache intact.
            // SAFETY: no slices escaped parse, and this mapping is read-only
            // over an immutable file. Refaults therefore see the same bytes.
            let _ = unsafe { map.unchecked_advise(memmap2::UncheckedAdvice::DontNeed) };
        }
        Ok(lexicon)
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
        let view = phrases.view(bytes);
        let phrase_bounds = view.phrase_bounds()?;
        // Materialize T9 initials while the validated postings are resident.
        // A first key must not walk the entire single-character table.
        let mut char_readings = HashMap::<char, SmallVec<[SyllableId; 4]>>::new();
        let mut previous_end = 0;
        for (id, pair) in bytes[singles.clone()].as_chunks::<8>().0.iter().enumerate() {
            let start = number(pair);
            let end = number(&pair[4..]);
            let entries = view.words.get(start..end).ok_or_else(invalid)?;
            if entries.is_empty() {
                continue;
            }
            // Each syllable owns a disjoint range, in sorted posting order.
            if start < previous_end {
                return Err(invalid());
            }
            previous_end = end;
            for entry in entries {
                let mut chars = text_at(strings, *entry).ok_or_else(invalid)?.chars();
                if let (Some(ch), None) = (chars.next(), chars.next()) {
                    let ids = char_readings.entry(ch).or_default();
                    if ids.len() < 4 && ids.last() != Some(&(id as SyllableId)) {
                        ids.push(id as SyllableId);
                    }
                }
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
            phrase_bounds,
            abbrev,
            t9,
            english,
            char_readings,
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
            bounds: &self.phrase_bounds,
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

    pub fn char_initial_for_t9(&self, ch: char, digit: u8) -> Option<char> {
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
        let ids = self.char_readings.get(&ch)?;
        for &id in ids {
            let b = SYLLABLES[id as usize].as_bytes()[0];
            if (lo..=hi).contains(&b) {
                return Some(b as char);
            }
        }
        None
    }
}
