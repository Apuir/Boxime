//! BXLM v1, little endian: magic, u32 version, four u32 counts, then
//! one sorted (u64 key, f32 log probability, f32 log backoff) array per order.
//! Keys use FNV-1a over UTF-8 tokens terminated by 0xff (invalid UTF-8).
use boxime_core::{BoximeError, BoximeResult};
use memmap2::Mmap;
use std::{
    collections::BTreeMap,
    fs::File,
    io::{BufWriter, Write},
    path::Path,
};

const HEADER: usize = 24;
const ENTRY: usize = 16;
const UNKNOWN: f32 = -20.0;

fn key(words: &[&str]) -> u64 {
    let mut hash = 0xcbf29ce484222325u64;
    for word in words {
        for byte in word.bytes().chain([0xff]) {
            hash = (hash ^ byte as u64).wrapping_mul(0x100000001b3);
        }
    }
    hash
}

#[derive(Default)]
pub struct StaticLmBuilder {
    orders: [BTreeMap<u64, (f32, f32)>; 4],
}

impl StaticLmBuilder {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn insert(&mut self, words: &[&str], log_prob: f32, backoff: f32) -> BoximeResult<()> {
        if !(1..=4).contains(&words.len())
            || words.contains(&"")
            || !log_prob.is_finite()
            || !backoff.is_finite()
        {
            return Err(BoximeError::InvalidArgument("invalid n-gram".into()));
        }
        self.orders[words.len() - 1].insert(key(words), (log_prob, backoff));
        Ok(())
    }

    pub fn write_to(&self, mut out: impl Write) -> BoximeResult<()> {
        out.write_all(b"BXLM\x01\0\0\0")?;
        for order in &self.orders {
            let count = u32::try_from(order.len())
                .map_err(|_| BoximeError::InvalidArgument("too many n-grams".into()))?;
            out.write_all(&count.to_le_bytes())?;
        }
        for order in &self.orders {
            for (hash, (prob, backoff)) in order {
                out.write_all(&hash.to_le_bytes())?;
                out.write_all(&prob.to_le_bytes())?;
                out.write_all(&backoff.to_le_bytes())?;
            }
        }
        out.flush()?;
        Ok(())
    }

    /// Publish new files by rename. Never overwrite a live mapping.
    pub fn save(&self, path: impl AsRef<Path>) -> BoximeResult<()> {
        self.write_to(BufWriter::new(File::create_new(path)?))
    }
}

pub struct StaticLm {
    map: Mmap,
    offsets: [usize; 5],
}

impl StaticLm {
    /// The mapped file must remain immutable for the lifetime of the LM.
    pub fn open(path: impl AsRef<Path>) -> BoximeResult<Self> {
        let file = File::open(path)?;
        // The model is distributed read-only and updated by atomic replacement.
        let map = unsafe { Mmap::map(&file)? };
        let invalid = || BoximeError::InvalidLexicon("invalid BXLM v1 header or length".into());
        if map.len() < HEADER || &map[..8] != b"BXLM\x01\0\0\0" {
            return Err(invalid());
        }
        let mut offsets = [HEADER; 5];
        for (i, &bytes) in map[8..HEADER].as_chunks::<4>().0.iter().enumerate() {
            let count = u32::from_le_bytes(bytes) as usize;
            offsets[i + 1] = offsets[i]
                .checked_add(count.checked_mul(ENTRY).ok_or_else(invalid)?)
                .ok_or_else(invalid)?;
        }
        if offsets[4] != map.len() {
            return Err(invalid());
        }
        Ok(Self { map, offsets })
    }

    fn lookup(&self, words: &[&str]) -> Option<(f32, f32)> {
        let n = words.len();
        let bytes = &self.map[self.offsets[n - 1]..self.offsets[n]];
        let (rows, _) = bytes.as_chunks::<ENTRY>();
        let i = rows
            .binary_search_by_key(&key(words), |r| {
                u64::from_le_bytes(r[..8].try_into().unwrap())
            })
            .ok()?;
        let prob = f32::from_le_bytes(rows[i][8..12].try_into().unwrap());
        let backoff = f32::from_le_bytes(rows[i][12..].try_into().unwrap());
        (prob.is_finite() && backoff.is_finite()).then_some((prob, backoff))
    }

    pub fn score_next(&self, context_words: &[&str], word: &str) -> f32 {
        let mut window = [""; 4];
        let n = context_words.len().min(3);
        window[3 - n..3].copy_from_slice(&context_words[context_words.len() - n..]);
        window[3] = word;
        let mut penalty = 0.0;
        for start in 3 - n..=3 {
            if let Some((prob, _)) = self.lookup(&window[start..]) {
                return penalty + prob;
            }
            if start < 3 {
                penalty += self.lookup(&window[start..3]).map_or(0.0, |e| e.1);
            }
        }
        penalty + self.lookup(&["<unk>"]).map_or(UNKNOWN, |e| e.0)
    }

    pub fn score_sequence_normalized(&self, context_words: &[&str], words: &[&str]) -> f32 {
        if words.is_empty() {
            return 0.0;
        }
        let mut history = [""; 3];
        let mut n = context_words.len().min(3);
        history[..n].copy_from_slice(&context_words[context_words.len() - n..]);
        let mut sum = 0.0_f64;
        for &word in words {
            sum += self.score_next(&history[..n], word) as f64;
            if n == 3 {
                history.rotate_left(1);
            } else {
                n += 1;
            }
            history[n - 1] = word;
        }
        (sum / words.len() as f64) as f32
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn roundtrip_and_backoff() {
        let dir = crate::TestDir::new();
        let path = dir.0.join("tiny.bxlm");
        let mut b = StaticLmBuilder::new();
        b.insert(&["甲", "乙", "丙", "丁"], -0.1, 0.).unwrap();
        b.insert(&["甲", "乙", "丙"], -1., -0.5).unwrap();
        b.insert(&["乙", "丙"], -2., -0.25).unwrap();
        b.insert(&["丙"], -3., -0.25).unwrap();
        b.insert(&["丁"], -4., 0.).unwrap();
        b.insert(&["<unk>"], -8., 0.).unwrap();
        b.save(&path).unwrap();
        let lm = StaticLm::open(path).unwrap();
        assert_eq!(lm.score_next(&["外", "甲", "乙", "丙"], "丁"), -0.1);
        assert_eq!(lm.score_next(&["甲", "乙", "丙"], "未"), -9.);
        assert_eq!(lm.score_next(&["甲", "乙"], "丙"), -1.);
        assert_eq!(
            lm.score_sequence_normalized(&["甲"], &["乙", "丙", "丁"]),
            (-9.1f64 / 3.) as f32
        );
        assert_eq!(lm.score_sequence_normalized(&[], &["丁"; 31]), -4.);
        assert_eq!(lm.score_sequence_normalized(&[], &[]), 0.);
    }
    #[test]
    fn rejects_invalid_order_and_truncated_file() {
        let mut b = StaticLmBuilder::new();
        assert!(b.insert(&[], 0., 0.).is_err());
        b.insert(&["a"], -1., 0.).unwrap();
        let dir = crate::TestDir::new();
        let path = dir.0.join("bad");
        let mut file = File::create(&path).unwrap();
        b.write_to(&mut file).unwrap();
        file.set_len(HEADER as u64).unwrap();
        assert!(StaticLm::open(path).is_err());
    }
}
