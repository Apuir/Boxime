//! Boxime Design System. Colors are opaque sRGB packed as 0xAARRGGBB.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ThemeStyle {
    #[default]
    Craft,
    ClassicCrisp,
    Dynamic,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CraftAccent {
    #[default]
    KraftAmber,
    CrispCobalt,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ThemePalette {
    pub keyboard_bg: u32,
    pub key_bg: u32,
    pub function_key_bg: u32,
    pub key_pressed: u32,
    pub key_text: u32,
    pub hint_text: u32,
    pub accent: u32,
    pub accent_text: u32,
    pub key_shadow: u32,
    pub corner_radius_dp: f32,
    pub elevation_dp: f32,
}

impl ThemeStyle {
    /// Only Dynamic uses the seed. Alpha is discarded so contrast is independent
    /// of the wallpaper or app behind the keyboard.
    pub fn palette(self, dark: bool, seed_argb: u32) -> ThemePalette {
        match self {
            Self::Craft => ThemePalette::craft(dark, CraftAccent::KraftAmber),
            Self::ClassicCrisp => ThemePalette::classic_crisp(dark),
            Self::Dynamic => ThemePalette::dynamic(dark, seed_argb),
        }
    }
}

impl ThemePalette {
    pub fn craft(dark: bool, accent: CraftAccent) -> Self {
        let accent = match accent {
            CraftAccent::KraftAmber => 0xffd97724,
            CraftAccent::CrispCobalt => 0xff2b6cf6,
        };
        let tone = |day, night| if dark { night } else { day };
        Self {
            keyboard_bg: tone(0xffe8e2d9, 0xff141210),
            key_bg: tone(0xfffffdf8, 0xff2d2825),
            function_key_bg: tone(0xffdcd4c8, 0xff201c1a),
            key_pressed: tone(0xffcec3b4, 0xff463f3a),
            key_text: tone(0xff221d18, 0xfff5efe8),
            hint_text: tone(0xff53493e, 0xffbeb5ac),
            key_shadow: tone(0xffc0b4a4, 0xff0b0908),
            accent,
            accent_text: on_color(accent),
            corner_radius_dp: 12.0,
            elevation_dp: if dark { 0.75 } else { 1.0 },
        }
    }

    fn classic_crisp(dark: bool) -> Self {
        let tone = |day, night| if dark { night } else { day };
        let accent = 0xff2b6cf6;
        Self {
            keyboard_bg: tone(0xffd2d7de, 0xff08090b),
            key_bg: tone(0xffffffff, 0xff26292e),
            function_key_bg: tone(0xffe9edf2, 0xff383c42),
            key_pressed: tone(0xffb5c5df, 0xff505762),
            key_text: tone(0xff08090b, 0xffffffff),
            hint_text: tone(0xff303641, 0xffe4e8ed),
            key_shadow: tone(0xffa8aeb6, 0xff08090b),
            accent,
            accent_text: on_color(accent),
            corner_radius_dp: 5.0,
            elevation_dp: 0.0,
        }
    }

    fn dynamic(dark: bool, seed: u32) -> Self {
        // Bound each channel independently. In light mode the darkest key
        // channel is 165 and the lightest ink is 57. In dark mode the
        // lightest key channel is 101 and the darkest ink is 237.
        let tint = |day: (u8, f32), night: (u8, f32)| {
            let (gray, weight) = if dark { night } else { day };
            mix(u32::from(gray) * 0x010101, seed, weight)
        };
        let accent = if dark {
            mix(seed, 0xffffff, 0.40)
        } else {
            mix(seed, 0, 0.22)
        };
        Self {
            keyboard_bg: tint((226, 0.10), (18, 0.06)),
            key_bg: tint((255, 0.04), (48, 0.11)),
            function_key_bg: tint((232, 0.10), (33, 0.09)),
            key_pressed: tint((199, 0.17), (68, 0.12)),
            key_text: tint((19, 0.06), (255, 0.03)),
            hint_text: tint((40, 0.08), (230, 0.04)),
            key_shadow: tint((155, 0.15), (6, 0.03)),
            accent,
            accent_text: on_color(accent),
            corner_radius_dp: 12.0,
            elevation_dp: if dark { 0.75 } else { 1.0 },
        }
    }
}

fn mix(from: u32, to: u32, weight: f32) -> u32 {
    let blend = |shift| {
        let a = ((from >> shift) & 255u32) as f32;
        let b = ((to >> shift) & 255u32) as f32;
        ((b - a).mul_add(weight, a).round() as u32) << shift
    };
    0xff000000u32 | blend(16) | blend(8) | blend(0)
}

fn luminance(color: u32) -> f64 {
    let linear = |shift| {
        let c = f64::from((color >> shift) & 255u32) / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
}

pub fn contrast_ratio(a: u32, b: u32) -> f64 {
    let (a, b) = (luminance(a), luminance(b));
    (a.max(b) + 0.05) / (a.min(b) + 0.05)
}

fn on_color(background: u32) -> u32 {
    let light = 0xffffffff;
    let dark = 0xff000000;
    if contrast_ratio(light, background) > contrast_ratio(dark, background) {
        light
    } else {
        dark
    }
}
