use serde::{Deserialize, Serialize};
use thiserror::Error;

/// Monotonic generation counter incremented on every state-mutating input event.
/// Async workers (NPU rescorer/NWP, background Rime jobs) drop results whose
/// generation no longer matches the engine's current generation.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default, Serialize, Deserialize,
)]
pub struct GenerationId(pub u64);

impl GenerationId {
    #[inline]
    pub fn next(self) -> Self {
        Self(self.0.wrapping_add(1))
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum InputMode {
    PinyinQwerty,
    PinyinT9,
    English,
    RimeNative { schema_id: String },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum KeyboardKind {
    T9,
    Qwerty,
    Number,
    Symbol,
    Emoji,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PunctuationMode {
    #[default]
    FullWidth,
    HalfWidth,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FrameStage {
    #[default]
    FastFrame0,
    AiRefinedFrame1,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FuzzyPinyinConfig {
    pub zh_z: bool,
    pub ch_c: bool,
    pub sh_s: bool,
    pub an_ang: bool,
    pub en_eng: bool,
    pub in_ing: bool,
    pub n_l: bool,
    pub h_f: bool,
    pub r_l: bool,
    pub k_g: bool,
    pub r_y: bool,
}

impl Default for FuzzyPinyinConfig {
    /// Safe 6-group default verified against Wanxiang benchmarks (avoids r/l, r/y ambiguity spikes).
    fn default() -> Self {
        Self {
            zh_z: true,
            ch_c: true,
            sh_s: true,
            an_ang: true,
            en_eng: true,
            in_ing: true,
            n_l: true,
            h_f: false,
            r_l: false,
            k_g: false,
            r_y: false,
        }
    }
}

impl FuzzyPinyinConfig {
    pub fn none() -> Self {
        Self {
            zh_z: false,
            ch_c: false,
            sh_s: false,
            an_ang: false,
            en_eng: false,
            in_ing: false,
            n_l: false,
            h_f: false,
            r_l: false,
            k_g: false,
            r_y: false,
        }
    }
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EngineConfig {
    pub fuzzy: FuzzyPinyinConfig,
    /// Empty selects full Pinyin. Only applies to PinyinQwerty.
    #[serde(default)]
    pub shuangpin: String,
    pub enable_abbreviation: bool,
    /// Short-input threshold for T9 abbreviation expansion (default 3; 4-digit full parses stay clean).
    pub t9_abbrev_max_len: usize,
    pub enable_typo_correction: bool,
    #[serde(default = "default_true")]
    pub enable_emoji_candidates: bool,
    #[serde(default = "default_true")]
    pub enable_prediction: bool,
    /// When true, commits and context updates silently pre-warm the Prefix KV-Cache
    /// without showing idle predictions until `KeyInput::RequestIdlePrediction` fires.
    #[serde(default)]
    pub defer_idle_prediction: bool,
    pub primary_block_size: usize,
    pub single_char_floor: usize,
    pub english_raw_head: bool,
    pub npu_enabled: bool,
    pub npu_timeout_ms: u64,
    pub undo_window_ms: u64,
}

impl Default for EngineConfig {
    fn default() -> Self {
        Self {
            fuzzy: FuzzyPinyinConfig::default(),
            shuangpin: String::new(),
            enable_abbreviation: true,
            t9_abbrev_max_len: 3,
            enable_typo_correction: true,
            enable_emoji_candidates: true,
            enable_prediction: true,
            defer_idle_prediction: false,
            primary_block_size: 10,
            single_char_floor: 30,
            english_raw_head: true,
            npu_enabled: true,
            npu_timeout_ms: 120,
            undo_window_ms: 8_000,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CandidateKind {
    /// Literal user input pinned at rank 0 on English keyboard.
    Raw,
    Sentence,
    Phrase,
    SingleChar,
    English,
    Emoji,
    Prediction,
    RimeNative,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CandidateSource {
    LatticeDecoder,
    SingleCharStream,
    UserLm,
    UserPinned,
    Revision,
    RimeEngine,
    NgramPrediction,
    NeuralNwp,
    PhraseIndex,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Candidate {
    pub id: u64,
    pub text: String,
    pub comment: Option<String>,
    /// Segmented pinyin reading for this candidate (e.g. "mo'mo", "ni'hao").
    #[serde(default)]
    pub pinyin: Option<String>,
    /// Number of input bytes/keys consumed from the current composing buffer.
    pub consumed_len: usize,
    /// Number of pinyin syllables represented (0 for raw/prediction/non-pinyin).
    pub syllable_count: usize,
    pub score: f32,
    pub kind: CandidateKind,
    pub source: CandidateSource,
    /// True if candidate was built using any abbreviation edge.
    pub is_abbreviation: bool,
    /// True if candidate has positive user preference and is a single emoji.
    pub is_pinned_emoji: bool,
    /// Net decayed preference from user LM (positive = boosted, negative = demoted).
    pub user_preference: f32,
}

/// Hard syllable lock selected by the user from the T9/Qwerty sidebar.
/// Decoder MUST keep `[raw_start..raw_end)` as a single atomic syllable without internal re-splitting.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct PinnedSyllable {
    pub raw_start: usize,
    pub raw_end: usize,
    pub syllable: String,
}

/// Candidate syllable displayed in the T9 left sidebar for disambiguation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PossibleSyllable {
    pub raw_start: usize,
    pub raw_end: usize,
    pub syllable: String,
    pub score: f32,
    #[serde(default)]
    pub selected: bool,
}

/// Per-editor policy, deliberately separate from persisted EngineConfig.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SessionPrivacy {
    #[default]
    Normal,
    Private,
    Password,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum KeyInput {
    BeginSession {
        privacy: SessionPrivacy,
    },
    Char {
        ch: char,
    },
    T9Digit {
        digit: u8,
    },
    EditSyllable {
        index: usize,
    },
    UndoRevision,
    Segment,
    Backspace,
    Space,
    Enter,
    Clear,
    SelectCandidate {
        index: usize,
    },
    DemoteCandidate {
        index: usize,
    },
    SelectPossibleSyllable {
        index: usize,
    },
    LoadMoreSingles,
    CommitText {
        text: String,
    },
    CommitPair {
        open: String,
        close: String,
    },
    SetContext {
        left_context: String,
    },
    /// Explicitly triggers idle next-word prediction after the UI dwell timer elapses.
    RequestIdlePrediction,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EngineSnapshot {
    pub generation: GenerationId,
    pub stage: FrameStage,
    pub mode: InputMode,
    pub raw_input: String,
    pub preedit: String,
    pub candidates: Vec<Candidate>,
    pub possible_syllables: Vec<PossibleSyllable>,
    pub committed_text: Option<String>,
    pub has_more_singles: bool,
    pub latency_us: u64,
    pub backend_tag: String,
}

impl EngineSnapshot {
    pub fn empty(generation: GenerationId, mode: InputMode) -> Self {
        Self {
            generation,
            stage: FrameStage::FastFrame0,
            mode,
            raw_input: String::new(),
            preedit: String::new(),
            candidates: Vec::new(),
            possible_syllables: Vec::new(),
            committed_text: None,
            has_more_singles: false,
            latency_us: 0,
            backend_tag: "idle".to_string(),
        }
    }
}

#[derive(Debug, Error)]
pub enum BoximeError {
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
    #[error("invalid lexicon format: {0}")]
    InvalidLexicon(String),
    #[error("rime runtime error: {0}")]
    Rime(String),
    #[error("ai runtime error: {0}")]
    Ai(String),
    #[error("storage error: {0}")]
    Storage(String),
    #[error("invalid argument: {0}")]
    InvalidArgument(String),
}

pub type BoximeResult<T> = Result<T, BoximeError>;
