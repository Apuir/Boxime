//! Keyboard viewport sizing, one-handed alignment, and floating card clamping.
//!
//! Coordinates are logical dp with origin at the top-left of the IME host window.

use serde::{Deserialize, Serialize};

use crate::Rect;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HorizontalAlign {
    Left,
    #[default]
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct OrientationGeometry {
    pub height_dp: f32,
    pub width_fraction: f32,
    pub bottom_offset_dp: f32,
    pub horizontal_align: HorizontalAlign,
    pub floating_enabled: bool,
    pub floating_auto_landscape: bool,
    /// `0.0` means adaptive width based on screen width.
    pub floating_width_dp: f32,
    pub floating_height_dp: f32,
    pub floating_x_fraction: f32,
    pub floating_y_fraction: f32,
}

impl Default for OrientationGeometry {
    fn default() -> Self {
        Self::portrait_default()
    }
}

impl OrientationGeometry {
    pub const PORTRAIT_MIN_HEIGHT_DP: f32 = 260.0;
    pub const PORTRAIT_MAX_HEIGHT_DP: f32 = 460.0;
    pub const PORTRAIT_DEFAULT_HEIGHT_DP: f32 = 352.0;

    pub const LANDSCAPE_MIN_HEIGHT_DP: f32 = 200.0;
    pub const LANDSCAPE_MAX_HEIGHT_DP: f32 = 340.0;
    pub const LANDSCAPE_DEFAULT_HEIGHT_DP: f32 = 268.0;

    pub const MIN_WIDTH_FRACTION: f32 = 0.68;
    pub const MAX_WIDTH_FRACTION: f32 = 1.0;
    pub const ONE_HANDED_DEFAULT_WIDTH_FRACTION: f32 = 0.84;

    pub const MAX_BOTTOM_OFFSET_DP: f32 = 96.0;

    pub const FLOATING_MIN_WIDTH_DP: f32 = 280.0;
    pub const FLOATING_MAX_WIDTH_DP: f32 = 520.0;
    pub const FLOATING_MIN_HEIGHT_DP: f32 = 220.0;
    pub const FLOATING_MAX_HEIGHT_DP: f32 = 420.0;
    pub const FLOATING_EDGE_MARGIN_DP: f32 = 8.0;
    pub const MAX_SCREEN_HEIGHT_RATIO: f32 = 0.72;

    pub const fn portrait_default() -> Self {
        Self {
            height_dp: Self::PORTRAIT_DEFAULT_HEIGHT_DP,
            width_fraction: 1.0,
            bottom_offset_dp: 0.0,
            horizontal_align: HorizontalAlign::Center,
            floating_enabled: false,
            floating_auto_landscape: true,
            floating_width_dp: 0.0,
            floating_height_dp: 320.0,
            floating_x_fraction: 0.5,
            floating_y_fraction: 0.84,
        }
    }

    pub const fn landscape_default() -> Self {
        Self {
            height_dp: Self::LANDSCAPE_DEFAULT_HEIGHT_DP,
            width_fraction: 1.0,
            bottom_offset_dp: 0.0,
            horizontal_align: HorizontalAlign::Center,
            floating_enabled: true,
            floating_auto_landscape: true,
            floating_width_dp: 0.0,
            floating_height_dp: 268.0,
            floating_x_fraction: 0.5,
            floating_y_fraction: 0.88,
        }
    }

    pub fn sanitized(self, is_landscape: bool) -> Self {
        let (min_h, max_h, def_h) = if is_landscape {
            (
                Self::LANDSCAPE_MIN_HEIGHT_DP,
                Self::LANDSCAPE_MAX_HEIGHT_DP,
                Self::LANDSCAPE_DEFAULT_HEIGHT_DP,
            )
        } else {
            (
                Self::PORTRAIT_MIN_HEIGHT_DP,
                Self::PORTRAIT_MAX_HEIGHT_DP,
                Self::PORTRAIT_DEFAULT_HEIGHT_DP,
            )
        };
        let finite_or = |v: f32, fallback: f32| if v.is_finite() { v } else { fallback };
        let floating_width = finite_or(self.floating_width_dp, 0.0);
        Self {
            height_dp: finite_or(self.height_dp, def_h).clamp(min_h, max_h),
            width_fraction: finite_or(self.width_fraction, 1.0)
                .clamp(Self::MIN_WIDTH_FRACTION, Self::MAX_WIDTH_FRACTION),
            bottom_offset_dp: finite_or(self.bottom_offset_dp, 0.0)
                .clamp(0.0, Self::MAX_BOTTOM_OFFSET_DP),
            horizontal_align: self.horizontal_align,
            floating_enabled: self.floating_enabled,
            floating_auto_landscape: self.floating_auto_landscape,
            floating_width_dp: if floating_width <= 0.0 {
                0.0
            } else {
                floating_width.clamp(Self::FLOATING_MIN_WIDTH_DP, Self::FLOATING_MAX_WIDTH_DP)
            },
            floating_height_dp: finite_or(
                self.floating_height_dp,
                if is_landscape { 268.0 } else { 320.0 },
            )
            .clamp(Self::FLOATING_MIN_HEIGHT_DP, Self::FLOATING_MAX_HEIGHT_DP),
            floating_x_fraction: finite_or(self.floating_x_fraction, 0.5).clamp(0.0, 1.0),
            floating_y_fraction: finite_or(self.floating_y_fraction, 0.85).clamp(0.0, 1.0),
        }
    }

    pub fn is_effectively_floating(
        &self,
        is_landscape: bool,
        smallest_width_dp: f32,
        session_dock_override: bool,
    ) -> bool {
        if session_dock_override {
            return false;
        }
        if self.floating_enabled {
            return true;
        }
        if is_landscape && self.floating_auto_landscape {
            return true;
        }
        smallest_width_dp >= 600.0 && self.floating_auto_landscape
    }

    pub fn adaptive_floating_width_dp(screen_width_dp: f32, is_landscape: bool) -> f32 {
        let ratio = if is_landscape { 0.54 } else { 0.84 };
        let max_safe = (screen_width_dp - Self::FLOATING_EDGE_MARGIN_DP * 2.0)
            .max(Self::FLOATING_MIN_WIDTH_DP.min(screen_width_dp));
        (screen_width_dp * ratio)
            .clamp(Self::FLOATING_MIN_WIDTH_DP, 460.0)
            .min(max_safe)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ScreenMetrics {
    pub width_dp: f32,
    pub height_dp: f32,
    pub is_landscape: bool,
    pub top_inset_dp: f32,
    pub bottom_inset_dp: f32,
    pub smallest_width_dp: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct ResolvedViewport {
    pub floating: bool,
    pub rect: Rect,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct FloatingDragResult {
    pub rect: Rect,
    pub x_fraction: f32,
    pub y_fraction: f32,
}

pub struct ViewportPlanner;

impl ViewportPlanner {
    pub fn resolve(geometry: OrientationGeometry, screen: ScreenMetrics) -> ResolvedViewport {
        Self::resolve_with_override(geometry, screen, false)
    }

    pub fn resolve_with_override(
        geometry: OrientationGeometry,
        screen: ScreenMetrics,
        session_dock_override: bool,
    ) -> ResolvedViewport {
        let g = geometry.sanitized(screen.is_landscape);
        let screen_w = screen.width_dp.max(1.0);
        let screen_h = screen.height_dp.max(1.0);
        let top_safe = screen.top_inset_dp.max(0.0).min(screen_h * 0.35);
        let bottom_safe = screen.bottom_inset_dp.max(0.0).min(screen_h * 0.35);
        let max_board_h = (screen_h * OrientationGeometry::MAX_SCREEN_HEIGHT_RATIO)
            .max(180.0)
            .min(screen_h);

        let floating = g.is_effectively_floating(
            screen.is_landscape,
            screen.smallest_width_dp,
            session_dock_override,
        );
        if floating {
            let margin = OrientationGeometry::FLOATING_EDGE_MARGIN_DP;
            let avail_w = (screen_w - margin * 2.0).max(1.0);
            let avail_h = (screen_h - top_safe - bottom_safe - margin * 2.0).max(1.0);
            let raw_w = if g.floating_width_dp > 0.0 {
                g.floating_width_dp
            } else {
                OrientationGeometry::adaptive_floating_width_dp(screen_w, screen.is_landscape)
            };
            let width = raw_w.min(avail_w);
            let height = g.floating_height_dp.min(max_board_h).min(avail_h);
            let travel_x = (avail_w - width).max(0.0);
            let travel_y = (avail_h - height).max(0.0);
            let left = margin + travel_x * g.floating_x_fraction;
            let top = top_safe + margin + travel_y * g.floating_y_fraction;
            ResolvedViewport {
                floating: true,
                rect: Rect {
                    left,
                    top,
                    width,
                    height,
                },
            }
        } else {
            let width = (screen_w * g.width_fraction).clamp(screen_w * 0.68, screen_w);
            let height = g.height_dp.min(max_board_h);
            let left = match g.horizontal_align {
                HorizontalAlign::Left => 0.0,
                HorizontalAlign::Center => (screen_w - width) * 0.5,
                HorizontalAlign::Right => screen_w - width,
            };
            let max_offset = (screen_h - top_safe - height).max(0.0);
            let bottom_offset = g.bottom_offset_dp.min(max_offset);
            let top = (screen_h - height - bottom_offset).max(top_safe);
            ResolvedViewport {
                floating: false,
                rect: Rect {
                    left,
                    top,
                    width,
                    height,
                },
            }
        }
    }

    /// Translates an active floating card while strictly clamping inside safe screen bounds.
    pub fn drag_floating(
        current: Rect,
        dx_dp: f32,
        dy_dp: f32,
        screen: ScreenMetrics,
    ) -> FloatingDragResult {
        let margin = OrientationGeometry::FLOATING_EDGE_MARGIN_DP;
        let screen_w = screen.width_dp.max(1.0);
        let screen_h = screen.height_dp.max(1.0);
        let top_safe = screen.top_inset_dp.max(0.0).min(screen_h * 0.35);
        let bottom_safe = screen.bottom_inset_dp.max(0.0).min(screen_h * 0.35);

        let min_left = margin;
        let max_left = (screen_w - margin - current.width).max(min_left);
        let min_top = top_safe + margin;
        let max_top = (screen_h - bottom_safe - margin - current.height).max(min_top);

        let dx = if dx_dp.is_finite() { dx_dp } else { 0.0 };
        let dy = if dy_dp.is_finite() { dy_dp } else { 0.0 };

        let left = (current.left + dx).clamp(min_left, max_left);
        let top = (current.top + dy).clamp(min_top, max_top);
        let travel_x = (max_left - min_left).max(0.0);
        let travel_y = (max_top - min_top).max(0.0);

        FloatingDragResult {
            rect: Rect {
                left,
                top,
                width: current.width,
                height: current.height,
            },
            x_fraction: if travel_x > 1e-4 {
                ((left - min_left) / travel_x).clamp(0.0, 1.0)
            } else {
                0.5
            },
            y_fraction: if travel_y > 1e-4 {
                ((top - min_top) / travel_y).clamp(0.0, 1.0)
            } else {
                0.5
            },
        }
    }
}
