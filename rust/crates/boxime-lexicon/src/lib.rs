//! Wanxiang compiler and memory-mapped Boxime lexicon.
pub mod binary;
pub mod pack;
pub mod pinyin;
pub mod store;
pub mod wanxiang;

pub use binary::{LexiconBuilder, WordEntry};
pub use pinyin::{SyllableId, syllable_id, t9_syllables};
pub use store::{MmapLexicon, PhraseCursor};
pub type Lexicon = MmapLexicon;
