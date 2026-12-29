use boxime_core::{KeyboardKind, PunctuationMode};
use boxime_layout::{self as layout, KeyboardSpec, LayoutPreferences, ThemePalette, ThemeStyle};

pub fn layout_spec(
    kind: KeyboardKind,
    prefs: &LayoutPreferences,
    punct: PunctuationMode,
) -> KeyboardSpec {
    match kind {
        KeyboardKind::Qwerty => layout::build_qwerty(prefs, punct, true),
        KeyboardKind::T9 => layout::build_t9(prefs, punct),
        KeyboardKind::Number => layout::build_number(prefs),
        KeyboardKind::Symbol => layout::build_symbol(&[]),
        KeyboardKind::Emoji => {
            let recent = [
                "😀", "😂", "🥹", "😊", "😍", "😘", "😎", "😭", "🤔", "😅", "👍", "👏", "🙏", "❤️",
                "🎉", "🔥", "🌹", "✨", "💪", "👌",
            ]
            .map(String::from);
            let mut spec = layout::build_symbol(&recent);
            spec.kind = kind;
            spec
        }
    }
}

pub fn theme_palette(style: ThemeStyle, dark: bool, seed: u32) -> ThemePalette {
    style.palette(dark, seed)
}
