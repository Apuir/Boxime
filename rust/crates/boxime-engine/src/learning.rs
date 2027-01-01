use boxime_core::{BoximeError, BoximeResult, Candidate};
use boxime_ranker::UserLmStore;
use boxime_ranker::user_lm::words::{PersonalWord, WordCommand, WordData};
use crossbeam_channel::{Sender, bounded, unbounded};
use std::{
    collections::HashMap,
    path::Path,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    thread::{self, JoinHandle},
};

enum Write {
    Commit(String, String, u64),
    Demote(String, String, u64),
    Undo(String, u64, u64),
    Reset(Sender<BoximeResult<()>>),
    Manage(WordCommand, Sender<BoximeResult<WordData>>),
    Compound(PersonalWord),
}

impl Write {
    fn apply(self, store: &UserLmStore) -> BoximeResult<()> {
        match self {
            Self::Commit(prev, word, now) => store.record_commit(prev.as_str(), &word, now),
            Self::Demote(prev, word, now) => store.record_demote(prev.as_str(), &word, now),
            Self::Undo(word, now, window) => {
                store.on_backspace_deleted(&word, now, window).map(drop)
            }
            Self::Compound(entry) => store.learn_compound(&entry),
            Self::Manage(cmd, reply) => {
                let _ = reply.send(store.manage(cmd));
                Ok(())
            }
            Self::Reset(reply) => {
                let _ = reply.send(store.reset_all());
                Ok(())
            }
        }
    }
}

struct Writer {
    tx: Sender<Write>,
    done: Arc<AtomicU64>,
    thread: JoinHandle<()>,
}

pub(crate) struct Learning {
    store: Arc<UserLmStore>,
    writer: Option<Writer>,
    sent: u64,
    // A key may arrive before SQLite publishes its cache update. Only override
    // affected words until their ordered writes have finished.
    pending: HashMap<String, (u64, f32)>,
    last: Option<(String, u64, f32)>,
}

impl Learning {
    pub fn open(path: Option<&Path>) -> BoximeResult<Self> {
        let path = path.unwrap_or(Path::new(":memory:"));
        let store = Arc::new(UserLmStore::open(path)?);
        let writer = if path == Path::new(":memory:") {
            None
        } else {
            let (tx, rx) = unbounded::<Write>();
            let db = store.clone();
            let done = Arc::new(AtomicU64::new(0));
            let progress = done.clone();
            let thread = thread::Builder::new()
                .name("boxime-learning".into())
                .spawn(move || {
                    for write in rx {
                        if let Err(e) = write.apply(&db) {
                            tracing::warn!(%e, "learning write failed");
                        }
                        progress.fetch_add(1, Ordering::Release);
                    }
                })?;
            Some(Writer { tx, done, thread })
        };
        Ok(Self {
            store,
            writer,
            sent: 0,
            pending: HashMap::new(),
            last: None,
        })
    }

    fn write(&mut self, op: Write) -> BoximeResult<()> {
        if let Some(writer) = &self.writer {
            writer
                .tx
                .send(op)
                .map_err(|_| BoximeError::Storage("learning worker stopped".into()))?;
            self.sent += 1;
            Ok(())
        } else {
            op.apply(&self.store)
        }
    }

    fn feedback(&mut self, op: Write, word: &str, provisional: f32) {
        if let Err(e) = self.write(op) {
            tracing::warn!(%e, "learning update failed");
        } else if self.writer.is_some() {
            self.pending
                .insert(word.into(), (self.sent, provisional.clamp(-4., 4.)));
        }
    }

    fn prune(&mut self) {
        if let Some(writer) = &self.writer {
            let done = writer.done.load(Ordering::Acquire);
            self.pending.retain(|_, (seq, _)| *seq > done);
        }
    }

    pub fn commit(&mut self, prev: &str, word: &str, now: u64) {
        self.prune();
        let before = self.pending.get(word).map_or_else(
            || self.store.net_preference(None, word, now),
            |&(_, value)| value,
        );
        self.feedback(
            Write::Commit(prev.into(), word.into(), now),
            word,
            before + std::f32::consts::LN_2,
        );
        self.last = Some((word.into(), now, before));
    }

    pub fn check_context(&mut self, context: &str) {
        if self
            .last
            .as_ref()
            .is_some_and(|(word, ..)| !context.ends_with(word))
        {
            self.last = None;
        }
    }

    pub fn demote(&mut self, prev: &str, word: &str, now: u64) {
        self.prune();
        let before = self.pending.get(word).map_or_else(
            || self.store.net_preference(Some(prev), word, now),
            |&(_, value)| value,
        );
        self.feedback(
            Write::Demote(prev.into(), word.into(), now),
            word,
            before - 1.5,
        );
        if self.last.as_ref().is_some_and(|(w, ..)| w == word) {
            self.last = None;
        }
    }

    pub fn undo_if_matches(&mut self, expected: &str, now: u64, window: u64) {
        if self
            .last
            .as_ref()
            .is_some_and(|(word, ..)| word == expected)
        {
            self.undo(now, window);
        }
    }

    pub fn undo(&mut self, now: u64, window: u64) {
        if let Some((word, time, before)) = self.last.take()
            && window > 0
            && now.checked_sub(time).is_some_and(|dt| dt <= window)
        {
            self.feedback(Write::Undo(word.clone(), now, window), &word, before - 1.);
        }
    }

    pub fn preferences(&mut self, candidates: &mut [Candidate], prev: Option<&str>, now: u64) {
        self.prune();
        for c in candidates {
            c.user_preference = self.pending.get(&c.text).map_or_else(
                || self.store.net_preference(prev, &c.text, now),
                |&(_, value)| value,
            );
        }
    }

    pub fn entries(&self) -> BoximeResult<Vec<PersonalWord>> {
        self.store.personal_words()
    }

    pub fn learn_compound(&mut self, entry: PersonalWord) -> BoximeResult<()> {
        self.write(Write::Compound(entry))
    }

    pub fn manage(&mut self, command: WordCommand) -> BoximeResult<WordData> {
        let readonly = matches!(command, WordCommand::List);
        let (tx, rx) = bounded(1);
        self.write(Write::Manage(command, tx))?;
        let data = rx
            .recv()
            .map_err(|_| BoximeError::Storage("learning worker stopped".into()))??;
        if !readonly {
            self.pending.clear();
            self.last = None;
        }
        Ok(data)
    }

    pub fn reset(&mut self) -> BoximeResult<()> {
        let (tx, rx) = bounded(1);
        self.write(Write::Reset(tx))?;
        rx.recv()
            .map_err(|_| BoximeError::Storage("learning worker stopped".into()))??;
        self.last = None;
        self.pending.clear();
        Ok(())
    }
}

impl Drop for Learning {
    fn drop(&mut self) {
        if let Some(writer) = self.writer.take() {
            drop(writer.tx);
            let _ = writer.thread.join();
        }
    }
}
