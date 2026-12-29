use serde::{Deserialize, Serialize};

pub struct SwipeUpMath;

impl SwipeUpMath {
    pub const DEFAULT_RATIO: f32 = 1.0;
    pub const MIN_RATIO: f32 = 0.4;
    pub const MAX_RATIO: f32 = 1.5;
    pub const DEFAULT_DIRECTION_TAN: f32 = 1.5;
    pub const MIN_DIRECTION_TAN: f32 = 0.5;
    pub const MAX_DIRECTION_TAN: f32 = 4.0;
    pub const MIN_DISTANCE_SLOP: f32 = 2.0;

    pub fn clamp_ratio(ratio: f32) -> f32 {
        if ratio.is_nan() {
            Self::DEFAULT_RATIO
        } else {
            ratio.clamp(Self::MIN_RATIO, Self::MAX_RATIO)
        }
    }

    pub fn clamp_direction_tan(tan: f32) -> f32 {
        if tan.is_nan() {
            Self::DEFAULT_DIRECTION_TAN
        } else {
            tan.clamp(Self::MIN_DIRECTION_TAN, Self::MAX_DIRECTION_TAN)
        }
    }

    pub fn threshold(key_height: f32, ratio: f32, min_distance: f32) -> f32 {
        (key_height * Self::clamp_ratio(ratio))
            .max(min_distance)
            .max(0.0)
    }

    /// dy is positive upwards (touch-down y minus current y).
    pub fn is_swipe_up(
        dx: f32,
        dy: f32,
        key_height: f32,
        ratio: f32,
        direction_tan: f32,
        touch_slop: f32,
    ) -> bool {
        dy > 0.0
            && dy >= Self::threshold(key_height, ratio, touch_slop * Self::MIN_DISTANCE_SLOP)
            && dy >= dx.abs() * Self::clamp_direction_tan(direction_tan)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Rect {
    pub left: f32,
    pub top: f32,
    pub width: f32,
    pub height: f32,
}

impl Rect {
    pub fn right(&self) -> f32 {
        self.left + self.width
    }
    pub fn bottom(&self) -> f32 {
        self.top + self.height
    }
}

/// Absolute pixel coordinates in the keyboard overlay, including negative y.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct KeyBubbleGeometry {
    pub body: Rect,
    pub pointer_x: f32,
    pub pointer_y: f32,
    pub pointer_half_width: f32,
    pub item_count: usize,
}

impl KeyBubbleGeometry {
    pub const BODY_HEIGHT_DP: f32 = 42.0;
    pub const ITEM_MIN_WIDTH_DP: f32 = 34.0;
    pub const BODY_TO_KEY_WIDTH_RATIO: f32 = 1.8;
    pub const SCREEN_MARGIN_DP: f32 = 2.0;
    const POINTER_DP: f32 = 6.0;

    pub fn compute(
        key_left: f32,
        key_top: f32,
        key_width: f32,
        screen_width: f32,
        density: f32,
        item_count: usize,
    ) -> Self {
        let density = density.max(0.0);
        let screen_width = screen_width.max(0.0);
        let item_count = item_count.max(1);
        let center = key_left + key_width * 0.5;
        let margin = (Self::SCREEN_MARGIN_DP * density).min(screen_width * 0.5);
        let available = screen_width - margin * 2.0;
        let width = (key_width * Self::BODY_TO_KEY_WIDTH_RATIO)
            .max(Self::ITEM_MIN_WIDTH_DP * density * item_count as f32)
            .min(available);
        let height = Self::BODY_HEIGHT_DP * density;
        let left = margin + (center - width * 0.5 - margin).clamp(0.0, available - width);
        let pointer = Self::POINTER_DP * density;
        let half = pointer.min(width * 0.5);
        // A parent overlay reserves space above the first row. Moving the bubble
        // down into the keyboard would put its choices beneath the finger.
        Self {
            body: Rect {
                left,
                top: key_top - pointer - height,
                width,
                height,
            },
            pointer_x: left + half + (center - left - half).clamp(0.0, width - 2.0 * half),
            pointer_y: key_top,
            pointer_half_width: half,
            item_count,
        }
    }

    pub fn hit_index(&self, finger_x: f32) -> usize {
        if self.body.width <= 0.0 {
            return 0;
        }
        let fraction = (finger_x - self.body.left) / self.body.width;
        ((fraction * self.item_count as f32) as usize).min(self.item_count.saturating_sub(1))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct NavShortcutBarPlan {
    pub left: Rect,
    pub cursor: Rect,
    pub right: Rect,
}

impl NavShortcutBarPlan {
    pub const SIDE_WIDTH_DP: f32 = 56.0;
    pub const CURSOR_STEP_DP: f32 = 12.0;
    pub const TAP_SLOP_DP: f32 = 12.0;

    pub fn bar_height_px(height_dp: f32, density: f32) -> f32 {
        (height_dp.max(0.0) * density.max(0.0)).round()
    }

    /// In fullscreen the bar and the system inset share the bottom edge.
    pub fn bottom_space_px(bar_height_px: f32, bottom_inset_px: f32) -> f32 {
        bar_height_px.max(bottom_inset_px).max(0.0)
    }

    pub fn geometry(width_px: f32, height_px: f32, density: f32) -> Self {
        let width = width_px.max(0.0);
        let side = (Self::SIDE_WIDTH_DP * density.max(0.0)).min(width * 0.5);
        let rect = |left, width| Rect {
            left,
            top: 0.0,
            width,
            height: height_px.max(0.0),
        };
        Self {
            left: rect(0.0, side),
            cursor: rect(side, width - 2.0 * side),
            right: rect(width - side, side),
        }
    }

    /// Count complete steps only, so the first step has the same dead zone in both directions.
    pub fn cursor_steps(dx: f32, step: f32) -> i32 {
        if step > 0.0 && dx.is_finite() {
            (dx / step) as i32
        } else {
            0
        }
    }
}
