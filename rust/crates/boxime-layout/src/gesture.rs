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

/// Floating capsule geometry in keyboard overlay coordinates (including negative y).
///
/// Follows Gboard-style smart anchoring: item 0 (the primary long-press choice) sits
/// directly above the pressed key. When expanding rightward would clip the right edge,
/// `reversed` is set so visual items expand leftward with `default_index = item_count - 1`
/// staying anchored directly above the user's finger.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct KeyBubbleGeometry {
    pub body: Rect,
    pub padding: f32,
    pub pointer_x: f32,
    pub pointer_y: f32,
    pub pointer_half_width: f32,
    pub item_count: usize,
    pub default_index: usize,
    pub reversed: bool,
}

impl KeyBubbleGeometry {
    pub const BODY_HEIGHT_DP: f32 = 48.0;
    pub const ITEM_MIN_WIDTH_DP: f32 = 42.0;
    pub const PADDING_DP: f32 = 5.0;
    pub const GAP_DP: f32 = 6.0;
    pub const SCREEN_MARGIN_DP: f32 = 6.0;

    pub fn compute(
        key_left: f32,
        key_top: f32,
        key_width: f32,
        screen_width: f32,
        density: f32,
        item_count: usize,
    ) -> Self {
        let density = density.max(0.0);
        Self::compute_with_metrics(
            key_left,
            key_top,
            key_width,
            screen_width,
            Self::ITEM_MIN_WIDTH_DP * density,
            Self::BODY_HEIGHT_DP * density,
            Self::PADDING_DP * density,
            Self::GAP_DP * density,
            Self::SCREEN_MARGIN_DP * density,
            item_count,
        )
    }

    #[allow(clippy::too_many_arguments)]
    pub fn compute_with_metrics(
        key_left: f32,
        key_top: f32,
        key_width: f32,
        screen_width: f32,
        per_item_width: f32,
        body_height: f32,
        padding: f32,
        gap: f32,
        screen_margin: f32,
        item_count: usize,
    ) -> Self {
        let screen_width = screen_width.max(0.0);
        let item_count = item_count.max(1);
        let center = key_left + key_width * 0.5;
        let margin = screen_margin.max(0.0).min(screen_width * 0.5);
        let available = (screen_width - margin * 2.0).max(0.0);
        let pad = padding.max(0.0).min(available * 0.25);
        let ideal_width = per_item_width.max(1.0) * item_count as f32 + pad * 2.0;
        let width = ideal_width.min(available);
        let cell_width = ((width - pad * 2.0).max(0.0)) / item_count as f32;

        // Try anchoring logical item 0 directly above the pressed key (expanding right).
        // If that overflows the right margin, flip to RTL expansion so item 0 stays on the
        // rightmost slot directly above the finger.
        let ltr_left = center - pad - cell_width * 0.5;
        let rtl_right = center + pad + cell_width * 0.5;
        let max_left = margin + (available - width).max(0.0);
        let (left, default_index, reversed) = if item_count > 1 && ltr_left + width > screen_width - margin {
            let left = (rtl_right - width).clamp(margin, max_left);
            (left, item_count - 1, true)
        } else {
            let left = ltr_left.clamp(margin, max_left);
            (left, 0, false)
        };

        let anchor_x = left + pad + cell_width * (default_index as f32 + 0.5);
        let height = body_height.max(0.0);
        let half = (gap.max(0.0)).min(width * 0.25);
        Self {
            body: Rect {
                left,
                top: key_top - gap.max(0.0) - height,
                width,
                height,
            },
            padding: pad,
            pointer_x: anchor_x.clamp(left + half, (left + width - half).max(left)),
            pointer_y: key_top,
            pointer_half_width: half,
            item_count,
            default_index,
            reversed,
        }
    }

    pub fn hit_index(&self, finger_x: f32) -> usize {
        let inner_width = (self.body.width - self.padding * 2.0).max(0.0);
        if inner_width <= 0.0 {
            return self.default_index.min(self.item_count.saturating_sub(1));
        }
        let fraction = ((finger_x - (self.body.left + self.padding)) / inner_width).clamp(0.0, 1.0);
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
