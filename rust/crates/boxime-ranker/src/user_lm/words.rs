use super::{Cache, Counts, UserLmStore, storage};
use boxime_core::{BoximeError, BoximeResult};
use rusqlite::{Connection, params};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct PersonalWord {
    pub word: String,
    pub code: String,
    #[serde(default)]
    pub short: String,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub weight: i32,
    #[serde(default)]
    pub automatic: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Preference {
    pub prev: String,
    pub word: String,
    pub good: f64,
    pub bad: f64,
    pub last_good: u64,
    pub last_bad: u64,
}

#[derive(Debug, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum WordCommand {
    List,
    Save {
        entry: PersonalWord,
        previous: Option<String>,
    },
    Forget {
        words: Vec<String>,
    },
    Import {
        entries: Vec<PersonalWord>,
        #[serde(default)]
        preferences: Vec<Preference>,
        overwrite: bool,
    },
}

#[derive(Debug, Serialize)]
pub struct WordData {
    pub entries: Vec<PersonalWord>,
    pub preferences: Vec<Preference>,
}

fn invalid() -> BoximeError {
    BoximeError::InvalidArgument("无效词条或编码".into())
}

fn valid_word(s: &str) -> bool {
    !s.trim().is_empty() && s.len() <= 256 && !s.chars().any(char::is_control)
}

fn upsert(db: &Connection, entry: &PersonalWord, overwrite: bool) -> BoximeResult<()> {
    let code = entry.code.trim().replace(' ', "'").to_ascii_lowercase();
    let short = entry.short.trim().to_ascii_lowercase();
    if !valid_word(&entry.word)
        || code.is_empty()
        || code.len() > 128
        || code.split("'").any(|s| s.is_empty())
        || !code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"'-._+#".contains(&b))
        || short.len() > 32
        || !short.bytes().all(|b| b.is_ascii_alphanumeric())
        || !(-4..=4).contains(&entry.weight)
    {
        return Err(invalid());
    }
    if !overwrite
        && db
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM personal WHERE word=?1)",
                [&entry.word],
                |r| r.get::<_, bool>(0),
            )
            .map_err(storage)?
    {
        return Ok(());
    }
    if entry.pinned {
        if overwrite {
            db.execute("UPDATE personal SET pinned=0 WHERE replace(code,'''','')=replace(?1,'''','')",[&code]).map_err(storage)?;
        } else if db.query_row("SELECT EXISTS(SELECT 1 FROM personal WHERE pinned AND replace(code,'''','')=replace(?1,'''',''))",[&code], |r| r.get::<_, bool>(0)).map_err(storage)? {
            return Ok(());
        }
    }
    db.execute("INSERT OR REPLACE INTO personal(word,code,short,pinned,weight,automatic) VALUES (?1,?2,?3,?4,?5,?6)",
        params![entry.word,code,short,entry.pinned,entry.weight,entry.automatic]).map_err(storage)?;
    Ok(())
}

fn forget(db: &Connection, word: &str) -> BoximeResult<()> {
    if !valid_word(word) {
        return Err(invalid());
    }
    db.execute(
        "DELETE FROM preferences WHERE word=?1 OR prev_word=?1",
        [word],
    )
    .map_err(storage)?;
    db.execute("DELETE FROM personal WHERE word=?1", [word])
        .map_err(storage)?;
    Ok(())
}

fn load_entries(db: &Connection) -> BoximeResult<Vec<PersonalWord>> {
    db.prepare("SELECT word, code, short, pinned, weight, automatic FROM personal ORDER BY pinned DESC, weight DESC, word").map_err(storage)?
        .query_map([], |r| Ok(PersonalWord {word:r.get(0)?,code:r.get(1)?,short:r.get(2)?,pinned:r.get(3)?,weight:r.get(4)?,automatic:r.get(5)?})).map_err(storage)?
        .collect::<Result<Vec<_>,_>>().map_err(storage)
}

impl UserLmStore {
    pub fn personal_words(&self) -> BoximeResult<Vec<PersonalWord>> {
        load_entries(&self.writer.lock().db)
    }

    pub fn learn_compound(&self, entry: &PersonalWord) -> BoximeResult<()> {
        upsert(&self.writer.lock().db, entry, false)
    }

    /// Serialize management operations behind the same FIFO as ordinary commits.
    /// Publish only a fully committed snapshot, including both orders of counts.
    pub fn manage(&self, command: WordCommand) -> BoximeResult<WordData> {
        let mut writer = self.writer.lock();
        let tx = writer.db.transaction().map_err(storage)?;
        let readonly = matches!(command, WordCommand::List);
        match command {
            WordCommand::List => {}
            WordCommand::Save { entry, previous } => {
                if let Some(prev) = previous
                    && prev != entry.word
                {
                    forget(&tx, &prev)?;
                }
                upsert(&tx, &entry, true)?;
            }
            WordCommand::Forget { words } => {
                for word in words {
                    forget(&tx, &word)?;
                }
            }
            WordCommand::Import {
                entries,
                preferences,
                overwrite,
            } => {
                if entries.len() > 20000 || preferences.len() > 100000 {
                    return Err(invalid());
                }
                for entry in entries {
                    upsert(&tx, &entry, overwrite)?;
                }
                for row in preferences {
                    if !(valid_word(&row.word)
                        && row.prev.len() <= 1024
                        && (0.0..=1e9).contains(&row.good)
                        && (0.0..=1e9).contains(&row.bad))
                    {
                        return Err(invalid());
                    }
                    let sql = if overwrite {
                        "INSERT OR REPLACE INTO preferences VALUES (?1,?2,?3,?4,?5,?6)"
                    } else {
                        "INSERT OR IGNORE INTO preferences VALUES (?1,?2,?3,?4,?5,?6)"
                    };
                    tx.prepare_cached(sql)
                        .map_err(storage)?
                        .execute(params![
                            row.prev,
                            row.word,
                            row.good,
                            row.bad,
                            row.last_good,
                            row.last_bad
                        ])
                        .map_err(storage)?;
                }
            }
        }
        let entries = load_entries(&tx)?;
        let preferences = tx.prepare("SELECT prev_word,word,good_count,bad_count,last_good_ms,last_bad_ms FROM preferences ORDER BY last_good_ms DESC,word,prev_word").map_err(storage)?
            .query_map([], |r| Ok(Preference {prev:r.get(0)?,word:r.get(1)?,good:r.get(2)?,bad:r.get(3)?,last_good:r.get(4)?,last_bad:r.get(5)?})).map_err(storage)?
            .collect::<Result<Vec<_>,_>>().map_err(storage)?;
        tx.commit().map_err(storage)?;
        if !readonly {
            let mut cache = Cache::default();
            for p in &preferences {
                cache.entry(p.prev.clone()).or_default().insert(
                    p.word.clone(),
                    Counts {
                        good: p.good,
                        bad: p.bad,
                        last_good: p.last_good,
                        last_bad: p.last_bad,
                    },
                );
            }
            writer.last = None;
            *self.cache.write() = cache;
        }
        Ok(WordData {
            entries,
            preferences,
        })
    }
}
