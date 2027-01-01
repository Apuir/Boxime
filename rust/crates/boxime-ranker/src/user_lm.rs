pub mod words;
use boxime_core::{BoximeError, BoximeResult};
use parking_lot::{Mutex, RwLock};
use rusqlite::{Connection, params};
use rustc_hash::FxHashMap;
use std::path::Path;

const HALF_LIFE_MS: f64 = 86_400_000.0;

fn decay(count: f64, last: u64, now: u64) -> f64 {
    count * (-(now.saturating_sub(last) as f64) / HALF_LIFE_MS).exp2()
}

#[derive(Clone, Copy, Default)]
struct Counts {
    good: f64,
    bad: f64,
    last_good: u64,
    last_bad: u64,
}

impl Counts {
    fn increment(&mut self, now: u64, good: bool) {
        // Rebase before incrementing so a new commit cannot revive old counts.
        let (count, last) = if good {
            (&mut self.good, &mut self.last_good)
        } else {
            (&mut self.bad, &mut self.last_bad)
        };
        *count = decay(*count, *last, now) + 1.0;
        *last = now;
    }

    fn preference(self, now: u64) -> f64 {
        decay(self.good, self.last_good, now).ln_1p() - decay(self.bad, self.last_bad, now)
    }
}

// Empty history is reserved for the unigram. Nested maps permit borrowed lookups.
type Cache = FxHashMap<String, FxHashMap<String, Counts>>;

struct LastCommit {
    prev: String,
    word: String,
    time: u64,
    before: [Counts; 2],
}

struct Writer {
    db: Connection,
    last: Option<LastCommit>,
}

/// Write operations belong on the persistence thread. Ranking only takes a
/// shared cache lock and does not wait for a SQLite transaction.
pub struct UserLmStore {
    writer: Mutex<Writer>,
    cache: RwLock<Cache>,
}

fn storage(e: rusqlite::Error) -> BoximeError {
    BoximeError::Storage(e.to_string())
}

impl UserLmStore {
    pub fn open(path: impl AsRef<Path>) -> BoximeResult<Self> {
        let db = Connection::open(path).map_err(storage)?;
        db.execute_batch(
            "PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            CREATE TABLE IF NOT EXISTS personal(
                word TEXT PRIMARY KEY, code TEXT NOT NULL, short TEXT NOT NULL,
                pinned INTEGER NOT NULL, weight INTEGER NOT NULL, automatic INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS preferences(
              prev_word TEXT NOT NULL, word TEXT NOT NULL,
              good_count REAL NOT NULL, bad_count REAL NOT NULL,
              last_good_ms INTEGER NOT NULL, last_bad_ms INTEGER NOT NULL,
              PRIMARY KEY(prev_word, word)
            ) WITHOUT ROWID;",
        )
        .map_err(storage)?;
        let mut cache = Cache::default();
        {
            let mut stmt = db.prepare("SELECT prev_word, word, good_count, bad_count, last_good_ms, last_bad_ms FROM preferences").map_err(storage)?;
            let mut rows = stmt.query([]).map_err(storage)?;
            while let Some(row) = rows.next().map_err(storage)? {
                cache
                    .entry(row.get(0).map_err(storage)?)
                    .or_default()
                    .insert(
                        row.get(1).map_err(storage)?,
                        Counts {
                            good: row.get(2).map_err(storage)?,
                            bad: row.get(3).map_err(storage)?,
                            last_good: row.get(4).map_err(storage)?,
                            last_bad: row.get(5).map_err(storage)?,
                        },
                    );
            }
        }
        Ok(Self {
            writer: Mutex::new(Writer { db, last: None }),
            cache: RwLock::new(cache),
        })
    }

    fn counts(&self, prev: &str, word: &str) -> [Counts; 2] {
        let cache = self.cache.read();
        let lookup = |p: &str| {
            cache
                .get(p)
                .and_then(|m| m.get(word))
                .copied()
                .unwrap_or_default()
        };
        [
            lookup(""),
            if prev.is_empty() {
                Counts::default()
            } else {
                lookup(prev)
            },
        ]
    }

    pub fn net_preference<'a>(
        &self,
        prev_word: impl Into<Option<&'a str>>,
        word: &str,
        now_ms: u64,
    ) -> f32 {
        let [uni, bi] = self.counts(prev_word.into().unwrap_or_default(), word);
        (uni.preference(now_ms) + bi.preference(now_ms)).clamp(-4., 4.) as f32
    }

    fn update(
        &self,
        db: &mut Connection,
        prev: &str,
        word: &str,
        mut counts: [Counts; 2],
        good: bool,
        now: u64,
    ) -> BoximeResult<()> {
        let tx = db.transaction().map_err(storage)?;
        let histories = &["", prev][..if prev.is_empty() { 1 } else { 2 }];
        for (&history, count) in histories.iter().zip(&mut counts) {
            count.increment(now, good);
            tx.prepare_cached(
                "INSERT OR REPLACE INTO preferences
                (prev_word,word,good_count,bad_count,last_good_ms,last_bad_ms)
                VALUES (?1,?2,?3,?4,?5,?6)",
            )
            .map_err(storage)?
            .execute(params![
                history,
                word,
                count.good,
                count.bad,
                count.last_good,
                count.last_bad
            ])
            .map_err(storage)?;
        }
        tx.commit().map_err(storage)?;
        let mut cache = self.cache.write();
        for (&history, count) in histories.iter().zip(counts) {
            cache
                .entry(history.to_owned())
                .or_default()
                .insert(word.to_owned(), count);
        }
        Ok(())
    }

    pub fn record_commit<'a>(
        &self,
        prev_word: impl Into<Option<&'a str>>,
        word: &str,
        now_ms: u64,
    ) -> BoximeResult<()> {
        let prev = prev_word.into().unwrap_or_default();
        if word.is_empty() {
            return Err(BoximeError::InvalidArgument("empty commit".into()));
        }
        let mut writer = self.writer.lock();
        let before = self.counts(prev, word);
        self.update(&mut writer.db, prev, word, before, true, now_ms)?;
        writer.last = Some(LastCommit {
            prev: prev.into(),
            word: word.into(),
            time: now_ms,
            before,
        });
        Ok(())
    }

    pub fn record_demote<'a>(
        &self,
        prev_word: impl Into<Option<&'a str>>,
        word: &str,
        now_ms: u64,
    ) -> BoximeResult<()> {
        let prev = prev_word.into().unwrap_or_default();
        if word.is_empty() {
            return Err(BoximeError::InvalidArgument("empty demote".into()));
        }
        let mut writer = self.writer.lock();
        let before = self.counts(prev, word);
        self.update(&mut writer.db, prev, word, before, false, now_ms)?;
        if writer.last.as_ref().is_some_and(|c| c.word == word) {
            writer.last = None;
        }
        Ok(())
    }

    pub fn on_backspace_deleted(
        &self,
        deleted_text: &str,
        now_ms: u64,
        undo_window_ms: u64,
    ) -> BoximeResult<bool> {
        let mut writer = self.writer.lock();
        let Writer { db, last } = &mut *writer;
        let Some(commit) = last else {
            return Ok(false);
        };
        if commit.word != deleted_text
            || now_ms
                .checked_sub(commit.time)
                .is_none_or(|dt| dt > undo_window_ms)
        {
            return Ok(false);
        }
        // Restore both pre-commit histories exactly, including their old decay clocks.
        self.update(db, &commit.prev, &commit.word, commit.before, false, now_ms)?;
        *last = None;
        Ok(true)
    }

    pub fn reset_all(&self) -> BoximeResult<()> {
        let mut writer = self.writer.lock();
        let tx = writer.db.transaction().map_err(storage)?;
        tx.execute("DELETE FROM preferences", []).map_err(storage)?;
        tx.execute("DELETE FROM personal WHERE automatic", [])
            .map_err(storage)?;
        tx.commit().map_err(storage)?;
        writer.last = None;
        self.cache.write().clear();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wal_reopen_decay_and_reset() {
        let dir = crate::TestDir::new();
        let path = dir.0.join("lm.db");
        let s = UserLmStore::open(&path).unwrap();
        let mode: String = s
            .writer
            .lock()
            .db
            .query_row("PRAGMA journal_mode", [], |r| r.get(0))
            .unwrap();
        assert_eq!(mode, "wal");
        s.record_commit("我", "好", 0).unwrap();
        drop(s);
        let s = UserLmStore::open(&path).unwrap();
        let day = HALF_LIFE_MS as u64;
        assert_eq!(s.net_preference(None, "好", day), 1.5f32.ln());
        assert_eq!(s.net_preference("我", "好", day), 2. * 1.5f32.ln());
        s.record_commit("你", "好", day).unwrap();
        assert_eq!(s.net_preference(None, "好", day), 2.5f32.ln());
        assert!(s.on_backspace_deleted("好", day, 8000).unwrap());
        drop(s);
        let s = UserLmStore::open(&path).unwrap();
        assert!((s.net_preference("你", "好", day) - (1.5f32.ln() - 2.)).abs() < 1e-6);
        s.record_commit(None, "好", day).unwrap();
        s.reset_all().unwrap();
        assert!(!s.on_backspace_deleted("好", day, 8000).unwrap());
        assert_eq!(
            UserLmStore::open(path)
                .unwrap()
                .net_preference("我", "好", day),
            0.
        );
    }

    #[test]
    fn undo_is_exact_once_and_time_bounded() {
        let s = UserLmStore::open(":memory:").unwrap();
        s.record_commit("很", "开心", 100).unwrap();
        assert!(!s.on_backspace_deleted("心", 200, 8000).unwrap());
        assert!(s.on_backspace_deleted("开心", 8100, 8000).unwrap());
        assert!(!s.on_backspace_deleted("开心", 8101, 8000).unwrap());
        assert_eq!(s.net_preference("很", "开心", 8100), -2.);
        assert_eq!(
            s.net_preference(None, "开心", 8100 + HALF_LIFE_MS as u64),
            -0.5
        );
        s.record_commit(None, "好", 10000).unwrap();
        assert!(!s.on_backspace_deleted("好", 18001, 8000).unwrap());
        assert!(s.net_preference(None, "好", 18001) > 0.);
    }

    #[test]
    fn explicit_demote_persists_negative_preference() {
        let dir = crate::TestDir::new();
        let path = dir.0.join("demote.db");
        let s = UserLmStore::open(&path).unwrap();
        s.record_demote("我", "号", 1000).unwrap();
        assert!(s.net_preference("我", "号", 1000) < 0.0);
        drop(s);
        let reopened = UserLmStore::open(&path).unwrap();
        assert!(reopened.net_preference("我", "号", 1000) < 0.0);
    }

    #[test]
    fn repeated_feedback_is_bounded() {
        let s = UserLmStore::open(":memory:").unwrap();
        for _ in 0..10 {
            s.record_commit("我", "想", 10).unwrap();
            s.record_commit("我", "像", 10).unwrap();
            assert!(s.on_backspace_deleted("像", 10, 8000).unwrap());
        }
        assert_eq!(s.net_preference("我", "想", 10), 4.);
        assert_eq!(s.net_preference("我", "像", 10), -4.);
    }

    #[test]
    fn failed_write_does_not_publish_or_forget_undo() {
        let s = UserLmStore::open(":memory:").unwrap();
        s.record_commit("一", "二", 1).unwrap();
        assert!(s.record_commit(None, "三", u64::MAX).is_err());
        assert_eq!(s.net_preference(None, "三", 1), 0.);
        assert!(s.on_backspace_deleted("二", 2, 8000).unwrap());
    }
}
