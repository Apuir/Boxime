//! Bounded keyboard edits over a single unlocked, delimiter-free run.
use boxime_lexicon::pinyin::{
    MAX_SYLLABLE_LEN, SYLLABLES, SyllableId, qwerty_adjacent_penalty, t9_syllables,
};
use rustc_hash::FxHashMap;
use smallvec::SmallVec;
use std::sync::LazyLock;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Edit {
    Neighbor,
    Slant,
    Swap,
    Missing,
    Repeat,
    Extra,
    Double,
    // Paired edges must advance together. Either half alone would change
    // a letter even when the other side is pinned or belongs to a different word.
    Across(SyllableId),
}

impl Edit {
    pub(super) fn cost(self) -> f32 {
        match self {
            Self::Repeat => -1.55,
            Self::Swap | Self::Across(_) => -1.55,
            Self::Neighbor => -1.6,
            Self::Slant => -2.05,
            Self::Missing => -2.0,
            Self::Extra => -2.6,
            Self::Double => -3.4,
        }
    }
}

#[derive(Default)]
struct Trie {
    next: [u16; 26],
    terminal: Option<SyllableId>,
}

struct Index {
    trie: Vec<Trie>,
    neighbors: [SmallVec<[(u8, Edit); 8]>; 26],
    missing: FxHashMap<[u8; MAX_SYLLABLE_LEN], SmallVec<[SyllableId; 4]>>,
}

static INDEX: LazyLock<Index> = LazyLock::new(|| {
    let mut idx = Index {
        trie: vec![Trie::default()],
        neighbors: std::array::from_fn(|i| {
            let a = b'a' + i as u8;
            let row = |b| {
                if b"qwertyuiop".contains(&b) {
                    0
                } else if b"asdfghjkl".contains(&b) {
                    1
                } else {
                    2
                }
            };
            (b'a'..=b'z')
                .filter(|&b| qwerty_adjacent_penalty(a as char, b as char).is_some())
                .map(|b| {
                    (
                        b,
                        if row(a) == row(b) {
                            Edit::Neighbor
                        } else {
                            Edit::Slant
                        },
                    )
                })
                .collect()
        }),
        missing: FxHashMap::default(),
    };
    for (id, syl) in SYLLABLES.iter().enumerate() {
        if matches!(*syl, "m" | "n" | "ng" | "hm" | "hng") {
            continue;
        }
        let mut node = 0;
        for (i, b) in syl.bytes().enumerate() {
            let slot = (b - b'a') as usize;
            if idx.trie[node].next[slot] == 0 {
                idx.trie[node].next[slot] = idx.trie.len() as u16;
                idx.trie.push(Trie::default());
            }
            node = idx.trie[node].next[slot] as usize;
            let mut key = [0; MAX_SYLLABLE_LEN];
            key[..i].copy_from_slice(&syl.as_bytes()[..i]);
            key[i..syl.len() - 1].copy_from_slice(&syl.as_bytes()[i + 1..]);
            idx.missing.entry(key).or_default().push(id as SyllableId);
        }
        idx.trie[node].terminal = Some(id as SyllableId);
    }
    idx
});

impl Index {
    fn step(&self, node: usize, b: u8) -> Option<usize> {
        let next = self.trie[node].next[(b - b'a') as usize];
        (next != 0).then_some(next as usize)
    }

    // At most two substitutions in a run of six letters. Invalid prefixes
    // stop immediately and the recursion never spans a syllable boundary.
    fn substitutions(
        &self,
        node: usize,
        rest: &[u8],
        depth: usize,
        edit: Option<Edit>,
        double: bool,
        emit: &mut impl FnMut(usize, SyllableId, Edit),
    ) {
        if let (Some(change), Some(id)) = (edit, self.trie[node].terminal)
            && (change != Edit::Double || depth >= 3)
        {
            emit(depth, id, change);
        }
        let Some((&ch, tail)) = rest.split_first() else {
            return;
        };
        if let Some(child) = self.step(node, ch) {
            self.substitutions(child, tail, depth + 1, edit, double, emit);
        }
        if edit.is_none() || (double && edit != Some(Edit::Double)) {
            for &(letter, change) in &self.neighbors[(ch - b'a') as usize] {
                if let Some(child) = self.step(node, letter) {
                    let next = if edit.is_some() { Edit::Double } else { change };
                    self.substitutions(child, tail, depth + 1, Some(next), double, emit);
                }
            }
        }
    }

    fn lookup(&self, bytes: &[u8]) -> Option<SyllableId> {
        let node = bytes.iter().try_fold(0, |i, &b| self.step(i, b))?;
        self.trie[node].terminal
    }
}

pub(super) fn visit(
    run: &[u8],
    extended: bool,
    double: bool,
    mut emit: impl FnMut(usize, SyllableId, Edit),
) {
    let index = &*INDEX;
    let n = run.len().min(MAX_SYLLABLE_LEN);
    let mut key = [0; MAX_SYLLABLE_LEN];
    index.substitutions(0, &run[..n], 0, None, double, &mut emit);
    if extended {
        for (i, &ch) in run.iter().enumerate().take(n) {
            key[i] = ch;
            if let Some(ids) = index.missing.get(&key) {
                for &id in ids {
                    emit(i + 1, id, Edit::Missing);
                }
            }
        }
    }

    let n = run.len().min(MAX_SYLLABLE_LEN * 2);
    let mut swapped = [0; MAX_SYLLABLE_LEN * 2];
    swapped[..n].copy_from_slice(&run[..n]);
    for i in 0..(n - 1).min(MAX_SYLLABLE_LEN) {
        if run[i] == run[i + 1] {
            continue;
        }
        swapped.swap(i, i + 1);
        for len in i + 2..=n.min(MAX_SYLLABLE_LEN) {
            if let Some(id) = index.lookup(&swapped[..len]) {
                emit(len, id, Edit::Swap);
            }
        }
        if extended && let Some(first) = index.lookup(&swapped[..=i]) {
            for len in i + 2..=n.min(i + 1 + MAX_SYLLABLE_LEN) {
                if let Some(next) = index.lookup(&swapped[i + 1..len]) {
                    emit(len, first, Edit::Across(next));
                }
            }
        }
        swapped.swap(i, i + 1);
    }

    if extended {
        let n = run.len().min(MAX_SYLLABLE_LEN + 1);
        for i in 0..n {
            let repeated = i > 0 && run[i] == run[i - 1];
            key[..i].copy_from_slice(&run[..i]);
            key[i..n - 1].copy_from_slice(&run[i + 1..n]);
            for len in (i + 1).max(3)..=n {
                if let Some(id) = index.lookup(&key[..len - 1]) {
                    emit(len, id, if repeated { Edit::Repeat } else { Edit::Extra });
                }
            }
        }
    }
}

pub(super) fn visit_t9(run: &str, mut emit: impl FnMut(usize, SyllableId, Edit)) {
    let n = run.len().min(MAX_SYLLABLE_LEN + 1);
    for i in 1..n {
        if run.as_bytes()[i] == run.as_bytes()[i - 1] {
            let mut key = [0; MAX_SYLLABLE_LEN];
            key[..i].copy_from_slice(&run.as_bytes()[..i]);
            key[i..n - 1].copy_from_slice(&run.as_bytes()[i + 1..n]);
            for len in (i + 1).max(3)..=n {
                for &id in t9_syllables(std::str::from_utf8(&key[..len - 1]).unwrap()) {
                    emit(len, id, Edit::Repeat);
                }
            }
        }
    }
}
