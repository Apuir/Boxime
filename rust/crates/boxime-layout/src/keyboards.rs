use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::bottom_row::{
    BottomKey, BottomKeyKind, BottomRowPlan, COLUMN, SIDE, hidden_counterparts,
};
pub use crate::symbols::{SymbolCategory, SymbolPair};
use crate::{KeyInput, KeyboardKind, PunctuationMode};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeyboardSpec {
    pub kind: KeyboardKind,
    pub rows: Vec<KeyRow>,
}

/// Only keys starting on this row are listed. The inset includes occupied columns.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeyRow {
    pub left_inset: f32,
    pub keys: Vec<KeySpec>,
}

impl KeyRow {
    fn new(left_inset: f32, keys: Vec<KeySpec>) -> Self {
        Self { left_inset, keys }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeySpec {
    pub width: f32,
    pub row_span: u8,
    pub visual: KeyVisual,
    pub label: String,
    pub alt: Option<String>,
    pub action: Option<KeyAction>,
    pub swipe_up: Option<KeyAction>,
    pub bubble: Vec<KeyBubbleItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum KeyVisual {
    Normal,
    Function,
    Accent,
    SidePanel {
        visible_rows: u8,
        items: Vec<KeyBubbleItem>,
    },
    SymbolGrid {
        columns: u8,
        visible_rows: u8,
        scrollable: bool,
        categories: Vec<SymbolCategory>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", content = "value", rename_all = "snake_case")]
pub enum KeyAction {
    Input(KeyInput),
    SwitchTo(KeyboardKind),
    SchemaSwitch,
    Shift,
    Resume,
    SelectCategory(usize),
}

impl KeyAction {
    fn literal(text: &str) -> Self {
        Self::Input(KeyInput::CommitText { text: text.into() })
    }

    /// Grid entries and recent symbols share insertion behavior.
    pub fn symbol(text: &str) -> Self {
        match SymbolPair::close_for(text) {
            Some(close) => Self::Input(KeyInput::CommitPair {
                open: text.into(),
                close: close.into(),
            }),
            None => Self::literal(text),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyBubbleItem {
    pub label: String,
    pub action: KeyAction,
}

impl KeyBubbleItem {
    fn new(label: &str, action: KeyAction) -> Self {
        Self {
            label: label.into(),
            action,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct LayoutPreferences {
    pub bottom_row: BottomRowPlan,
    pub qwerty_alt_symbols: BTreeMap<char, String>,
    pub t9_letter_groups: BTreeMap<u8, String>,
    /// Also used by handwriting.
    pub t9_sidebar_symbols: Vec<String>,
    pub number_sidebar_symbols: Vec<String>,
}

const LETTER_ROWS: [&str; 3] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"];
const ALTS: [&str; 26] = [
    "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "!", "@", "#", "$", "%", "&", "*", "(", ")",
    "'", "/", "-", "_", ":", ";", "?",
];
const GROUPS: [&str; 8] = ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"];

impl Default for LayoutPreferences {
    fn default() -> Self {
        Self {
            bottom_row: BottomRowPlan::default(),
            qwerty_alt_symbols: LETTER_ROWS
                .iter()
                .flat_map(|row| row.chars())
                .zip(ALTS.map(String::from))
                .collect(),
            t9_letter_groups: (2..=9).zip(GROUPS.map(String::from)).collect(),
            t9_sidebar_symbols: ["，", "。", "！", "？", "：", "~", "..."]
                .map(String::from)
                .into(),
            number_sidebar_symbols: "+-*/=~?!".chars().map(|c| c.to_string()).collect(),
        }
    }
}

impl KeySpec {
    fn key(width: f32, label: &str, visual: KeyVisual, action: KeyAction) -> Self {
        Self {
            width,
            row_span: 1,
            visual,
            label: label.into(),
            alt: None,
            action: Some(action),
            swipe_up: None,
            bubble: Vec::new(),
        }
    }

    fn function(width: f32, label: &str, action: KeyAction) -> Self {
        Self::key(width, label, KeyVisual::Function, action)
    }

    fn text(width: f32, text: &str) -> Self {
        Self::key(width, text, KeyVisual::Normal, KeyAction::literal(text))
    }

    fn panel(width: f32, row_span: u8, visual: KeyVisual) -> Self {
        Self {
            width,
            row_span,
            visual,
            label: String::new(),
            alt: None,
            action: None,
            swipe_up: None,
            bubble: Vec::new(),
        }
    }

    fn with_alt(mut self, label: &str, action: KeyAction) -> Self {
        self.alt = Some(label.into());
        self.swipe_up = Some(action);
        self
    }

    fn backspace(width: f32) -> Self {
        Self::function(width, "⌫", KeyAction::Input(KeyInput::Backspace))
    }

    fn enter(width: f32) -> Self {
        Self::key(
            width,
            "↵",
            KeyVisual::Accent,
            KeyAction::Input(KeyInput::Enter),
        )
    }
}

fn punctuation(symbol: &str, mode: PunctuationMode) -> &str {
    match (mode, symbol) {
        (PunctuationMode::FullWidth, ".") => "。",
        (PunctuationMode::FullWidth, ",") => "，",
        (PunctuationMode::HalfWidth, "。") => ".",
        (PunctuationMode::HalfWidth, "，") => ",",
        (PunctuationMode::HalfWidth, "！") => "!",
        (PunctuationMode::HalfWidth, "？") => "?",
        (PunctuationMode::HalfWidth, "：") => ":",
        _ => symbol,
    }
}

fn bottom_row(
    keys: impl IntoIterator<Item = BottomKey>,
    plan: &BottomRowPlan,
    mode: PunctuationMode,
    t9_space_zero: bool,
) -> KeyRow {
    use BottomKeyKind::*;
    let (dot_alt, comma_alt) = hidden_counterparts(plan.show_dot, plan.show_comma);
    let keys = keys
        .into_iter()
        .map(|BottomKey { kind, width }| match kind {
            SymbolPage => {
                KeySpec::function(width, "符号", KeyAction::SwitchTo(KeyboardKind::Symbol))
            }
            NumberPage => {
                KeySpec::function(width, "123", KeyAction::SwitchTo(KeyboardKind::Number))
            }
            SchemaSwitch => KeySpec::function(width, "中/英", KeyAction::SchemaSwitch),
            Space => {
                let space = KeySpec::key(
                    width,
                    "空格",
                    KeyVisual::Normal,
                    KeyAction::Input(KeyInput::Space),
                );
                if t9_space_zero {
                    space.with_alt("0", KeyAction::literal("0"))
                } else {
                    space
                }
            }
            Return => KeySpec::enter(width),
            Resume => KeySpec::function(width, "返回", KeyAction::Resume),
            Zero => KeySpec::text(width, "0"),
            Dot | Comma => {
                let (label, alt) = if kind == Dot {
                    (".", dot_alt)
                } else {
                    (",", comma_alt)
                };
                let key = KeySpec::text(width, punctuation(label, mode));
                if let Some(alt) = alt {
                    let alt = punctuation(alt, mode);
                    key.with_alt(alt, KeyAction::literal(alt))
                } else {
                    key
                }
            }
        })
        .collect();
    KeyRow::new(0.0, keys)
}

pub fn build_qwerty(
    prefs: &LayoutPreferences,
    mode: PunctuationMode,
    with_bubble: bool,
) -> KeyboardSpec {
    let mut rows = Vec::with_capacity(4);
    let mut defaults = ALTS.into_iter();
    for (index, letters) in LETTER_ROWS.iter().enumerate() {
        let mut keys = Vec::with_capacity(10);
        if index == 2 {
            keys.push(KeySpec::function(0.15, "⇧", KeyAction::Shift));
        }
        for (ch, default) in letters.chars().zip(defaults.by_ref()) {
            let lower = ch.to_string();
            let upper = ch.to_ascii_uppercase();
            let alt = prefs
                .qwerty_alt_symbols
                .get(&ch)
                .map_or(default, String::as_str);
            let input = KeyAction::Input(KeyInput::Char { ch });
            // The home row shares one slot between both parentheses.
            let alternate = KeyAction::symbol(if alt == "()" { "(" } else { alt });
            let mut key = KeySpec::key(0.10, &lower, KeyVisual::Normal, input.clone())
                .with_alt(alt, alternate.clone());
            if with_bubble {
                // Qwerty 3-item bubble puts the top-right hint dead center (index 1):
                // hold & release = hint, slide left = lowercase, slide right = uppercase.
                key.bubble = vec![
                    KeyBubbleItem::new(&lower, input),
                    KeyBubbleItem::new(alt, alternate),
                    KeyBubbleItem::new(
                        &upper.to_string(),
                        KeyAction::Input(KeyInput::Char { ch: upper }),
                    ),
                ];
            }
            keys.push(key);
        }
        if index == 2 {
            keys.push(KeySpec::backspace(0.15));
        }
        rows.push(KeyRow::new(if index == 1 { 0.05 } else { 0.0 }, keys));
    }
    let plan = &prefs.bottom_row;
    rows.push(bottom_row(plan.qwerty_row(), plan, mode, false));
    KeyboardSpec {
        kind: KeyboardKind::Qwerty,
        rows,
    }
}

fn sidebar<'a>(symbols: impl Iterator<Item = &'a str>) -> KeySpec {
    let items = symbols
        .map(|label| KeyBubbleItem::new(label, KeyAction::symbol(label)))
        .collect();
    KeySpec::panel(
        SIDE,
        3,
        KeyVisual::SidePanel {
            visible_rows: 4,
            items,
        },
    )
}

fn keypad(
    kind: KeyboardKind,
    side: KeySpec,
    digit: impl Fn(u8) -> KeySpec,
    middle_right: KeySpec,
    lower_right: KeySpec,
    bottom: KeyRow,
) -> KeyboardSpec {
    KeyboardSpec {
        kind,
        rows: vec![
            KeyRow::new(
                0.0,
                vec![side, digit(1), digit(2), digit(3), KeySpec::backspace(SIDE)],
            ),
            KeyRow::new(SIDE, vec![digit(4), digit(5), digit(6), middle_right]),
            KeyRow::new(SIDE, vec![digit(7), digit(8), digit(9), lower_right]),
            bottom,
        ],
    }
}

pub fn build_t9(prefs: &LayoutPreferences, mode: PunctuationMode) -> KeyboardSpec {
    let plan = &prefs.bottom_row;
    let mut enter = KeySpec::enter(SIDE);
    enter.row_span = 2;
    keypad(
        KeyboardKind::T9,
        sidebar(
            prefs
                .t9_sidebar_symbols
                .iter()
                .map(|s| punctuation(s, mode)),
        ),
        |digit| {
            let number = digit.to_string();
            let (label, input, letters) = if digit == 1 {
                ("分词", KeyInput::Segment, "")
            } else {
                let group = prefs
                    .t9_letter_groups
                    .get(&digit)
                    .map_or(GROUPS[usize::from(digit - 2)], String::as_str);
                (group, KeyInput::T9Digit { digit }, group)
            };
            let mut key = KeySpec::key(COLUMN, label, KeyVisual::Normal, KeyAction::Input(input))
                .with_alt(&number, KeyAction::literal(&number));
            // Primary long-press choice is the digit (top-right hint), followed by each letter.
            let mut bubble = vec![KeyBubbleItem::new(&number, KeyAction::literal(&number))];
            for ch in letters.chars() {
                let text = ch.to_string();
                bubble.push(KeyBubbleItem::new(&text, KeyAction::literal(&text)));
            }
            key.bubble = bubble;
            key
        },
        KeySpec::function(SIDE, "清空", KeyAction::Input(KeyInput::Clear)),
        enter,
        bottom_row(plan.t9_row(), plan, mode, true),
    )
}

pub fn build_number(prefs: &LayoutPreferences) -> KeyboardSpec {
    let plan = &prefs.bottom_row;
    keypad(
        KeyboardKind::Number,
        sidebar(prefs.number_sidebar_symbols.iter().map(String::as_str)),
        |digit| KeySpec::text(COLUMN, &digit.to_string()),
        KeySpec::text(SIDE, "@"),
        KeySpec::text(SIDE, "."),
        bottom_row(plan.number_row(), plan, PunctuationMode::HalfWidth, false),
    )
}

pub fn build_symbol(recent_symbols: &[String]) -> KeyboardSpec {
    let categories = crate::symbols::categories(recent_symbols);
    let items = categories
        .iter()
        .enumerate()
        .map(|(i, category)| KeyBubbleItem::new(&category.name, KeyAction::SelectCategory(i)))
        .collect();
    let side = KeySpec::panel(
        SIDE,
        3,
        KeyVisual::SidePanel {
            visible_rows: 4,
            items,
        },
    );
    let grid = KeySpec::panel(
        1.0 - SIDE,
        4,
        KeyVisual::SymbolGrid {
            columns: 5,
            visible_rows: 5,
            scrollable: true,
            categories,
        },
    );
    KeyboardSpec {
        kind: KeyboardKind::Symbol,
        rows: vec![
            KeyRow::new(0.0, vec![side, grid]),
            KeyRow::new(0.0, vec![]),
            KeyRow::new(0.0, vec![]),
            KeyRow::new(
                0.0,
                vec![KeySpec::function(SIDE, "返回", KeyAction::Resume)],
            ),
        ],
    }
}

pub fn build_emoji(recent_emojis: &[String]) -> KeyboardSpec {
    let categories = crate::emojis::categories(recent_emojis);
    let items = categories
        .iter()
        .enumerate()
        .map(|(i, category)| KeyBubbleItem::new(&category.name, KeyAction::SelectCategory(i)))
        .collect();
    let side = KeySpec::panel(
        SIDE,
        3,
        KeyVisual::SidePanel {
            visible_rows: 4,
            items,
        },
    );
    let grid = KeySpec::panel(
        1.0 - SIDE,
        4,
        KeyVisual::SymbolGrid {
            columns: 6,
            visible_rows: 5,
            scrollable: true,
            categories,
        },
    );
    KeyboardSpec {
        kind: KeyboardKind::Emoji,
        rows: vec![
            KeyRow::new(0.0, vec![side, grid]),
            KeyRow::new(0.0, vec![]),
            KeyRow::new(0.0, vec![]),
            KeyRow::new(
                0.0,
                vec![KeySpec::function(SIDE, "返回", KeyAction::Resume)],
            ),
        ],
    }
}
