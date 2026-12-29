use serde::{Deserialize, Serialize};

pub(crate) const SIDE: f32 = 0.17;
pub(crate) const COLUMN: f32 = 0.22;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct BottomRowPlan {
    pub schema_switch_on_right: bool,
    pub show_dot: bool,
    pub show_comma: bool,
}

impl Default for BottomRowPlan {
    fn default() -> Self {
        Self {
            schema_switch_on_right: false,
            show_dot: true,
            show_comma: true,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BottomKeyKind {
    SymbolPage,
    NumberPage,
    SchemaSwitch,
    Dot,
    Space,
    Comma,
    Return,
    Resume,
    Zero,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BottomKey {
    pub kind: BottomKeyKind,
    pub width: f32,
}

impl BottomKey {
    fn new(kind: BottomKeyKind, width: f32) -> Self {
        Self { kind, width }
    }
}

impl BottomRowPlan {
    fn switches(&self) -> (BottomKeyKind, BottomKeyKind) {
        use BottomKeyKind::*;
        if self.schema_switch_on_right {
            (NumberPage, SchemaSwitch)
        } else {
            (SchemaSwitch, NumberPage)
        }
    }

    pub fn qwerty_row(&self) -> Vec<BottomKey> {
        use BottomKeyKind::*;
        let (left, right) = self.switches();
        let mut keys = Vec::with_capacity(7);
        keys.push(BottomKey::new(SymbolPage, 0.13));
        keys.push(BottomKey::new(
            left,
            if self.show_dot { 0.12 } else { 0.21 },
        ));
        if self.show_dot {
            keys.push(BottomKey::new(Dot, 0.09));
        }
        keys.push(BottomKey::new(Space, 0.30));
        if self.show_comma {
            keys.push(BottomKey::new(Comma, 0.09));
        }
        keys.push(BottomKey::new(
            right,
            if self.show_comma { 0.12 } else { 0.21 },
        ));
        keys.push(BottomKey::new(Return, 0.15));
        keys
    }

    /// The last column belongs to the previous row's two-row Return.
    pub fn t9_row(&self) -> [BottomKey; 4] {
        let (left, right) = self.switches();
        [
            BottomKey::new(BottomKeyKind::SymbolPage, SIDE),
            BottomKey::new(left, COLUMN),
            BottomKey::new(BottomKeyKind::Space, COLUMN),
            BottomKey::new(right, COLUMN),
        ]
    }

    pub fn number_row(&self) -> [BottomKey; 5] {
        use BottomKeyKind::*;
        let middle = if self.schema_switch_on_right {
            [Resume, Space, Zero]
        } else {
            [Space, Zero, Resume]
        };
        [
            BottomKey::new(SymbolPage, SIDE),
            BottomKey::new(middle[0], COLUMN),
            BottomKey::new(middle[1], COLUMN),
            BottomKey::new(middle[2], COLUMN),
            BottomKey::new(Return, SIDE),
        ]
    }
}

/// ASCII alternates for (dot, comma), before applying the punctuation mode.
pub fn hidden_counterparts(
    show_dot: bool,
    show_comma: bool,
) -> (Option<&'static str>, Option<&'static str>) {
    match (show_dot, show_comma) {
        (true, false) => (Some(","), None),
        (false, true) => (None, Some(".")),
        _ => (None, None),
    }
}
