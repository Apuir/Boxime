use super::*;
use PunctuationMode::{FullWidth, HalfWidth};

fn near(actual: f32, expected: f32) {
    assert!((actual - expected).abs() < 1e-5, "{actual} != {expected}");
}

#[test]
fn qwerty_transfers_width_to_adjacent_switches() {
    for show_dot in [false, true] {
        for show_comma in [false, true] {
            let plan = BottomRowPlan {
                show_dot,
                show_comma,
                ..Default::default()
            };
            let row = plan.qwerty_row();
            near(row.iter().map(|k| k.width).sum(), 1.0);
            assert_eq!(row[1].width, if show_dot { 0.12 } else { 0.21 });
            assert_eq!(
                row[row.len() - 2].width,
                if show_comma { 0.12 } else { 0.21 }
            );
            assert_eq!(row.iter().any(|k| k.kind == BottomKeyKind::Dot), show_dot);
            assert_eq!(
                row.iter().any(|k| k.kind == BottomKeyKind::Comma),
                show_comma
            );
            let space = row
                .iter()
                .position(|k| k.kind == BottomKeyKind::Space)
                .unwrap();
            near(row[..space].iter().map(|k| k.width).sum(), 0.34);
            near(row[space].width, 0.30);
        }
    }
}

#[test]
fn only_a_lone_punctuation_key_gets_a_counterpart() {
    assert_eq!(hidden_counterparts(true, true), (None, None));
    assert_eq!(hidden_counterparts(false, false), (None, None));
    assert_eq!(hidden_counterparts(false, true), (None, Some(".")));
    assert_eq!(hidden_counterparts(true, false), (Some(","), None));
    for (mode, dot, comma) in [(FullWidth, "。", "，"), (HalfWidth, ".", ",")] {
        for (visible, label, alt) in [(true, dot, comma), (false, comma, dot)] {
            let mut prefs = LayoutPreferences::default();
            prefs.bottom_row.show_dot = visible;
            prefs.bottom_row.show_comma = !visible;
            let board = build_qwerty(&prefs, mode, true);
            let key = board.rows[3]
                .keys
                .iter()
                .find(|k| k.label == label)
                .unwrap();
            assert_eq!(key.alt.as_deref(), Some(alt));
            assert_eq!(key.swipe_up, Some(KeyAction::symbol(alt)));
        }
    }
}

#[test]
fn number_resume_tracks_123_on_both_keyboards() {
    use BottomKeyKind::*;
    for right in [true, false] {
        let plan = BottomRowPlan {
            schema_switch_on_right: right,
            ..Default::default()
        };
        let row = plan.number_row();
        let middle = if right {
            [Resume, Space, Zero]
        } else {
            [Space, Zero, Resume]
        };
        assert_eq!(row[1..4].iter().map(|k| k.kind).collect::<Vec<_>>(), middle);
        assert_eq!(row.map(|k| k.width), [0.17, 0.22, 0.22, 0.22, 0.17]);
        let index = if right { 1 } else { 3 };
        assert_eq!(row[index].kind, Resume);
        assert_eq!(plan.t9_row()[index].kind, NumberPage);
        assert_eq!(
            plan.qwerty_row()[if right { 1 } else { 5 }].kind,
            NumberPage
        );
    }
}

#[test]
fn rows_fill_the_keyboard_including_spans_and_insets() {
    let prefs = LayoutPreferences::default();
    for board in [
        build_t9(&prefs, FullWidth),
        build_number(&prefs),
        build_qwerty(&prefs, FullWidth, true),
        build_symbol(&[]),
    ] {
        assert_eq!(board.rows.len(), 4);
        let mut occupied = [0.0; 4];
        for (i, row) in board.rows.iter().enumerate() {
            for key in &row.keys {
                for width in &mut occupied[i..i + usize::from(key.row_span)] {
                    *width += key.width;
                }
            }
            if board.kind == KeyboardKind::Qwerty {
                occupied[i] += row.left_inset * 2.0;
            }
            near(occupied[i], 1.0);
        }
    }
}

fn panel(key: &KeySpec) -> &[KeyBubbleItem] {
    assert_eq!((key.width, key.row_span), (0.17, 3));
    let KeyVisual::SidePanel {
        visible_rows: 4,
        items,
    } = &key.visual
    else {
        panic!("expected sidebar")
    };
    items
}

#[test]
fn t9_and_number_align_digit_columns_and_sidebars() {
    let prefs = LayoutPreferences::default();
    let t9 = build_t9(&prefs, FullWidth);
    let number = build_number(&prefs);
    for board in [&t9, &number] {
        let items = panel(&board.rows[0].keys[0]);
        let text: String = items.iter().map(|item| item.label.as_str()).collect();
        assert_eq!(
            text,
            if board.kind == KeyboardKind::T9 {
                "，。！？：~..."
            } else {
                "+-*/=~?!"
            }
        );
        for (i, row) in board.rows[..3].iter().enumerate() {
            let start = usize::from(i == 0);
            near(row.left_inset + start as f32 * 0.17, 0.17);
            assert_eq!(
                row.keys[start..]
                    .iter()
                    .map(|k| k.width)
                    .collect::<Vec<_>>(),
                [0.22, 0.22, 0.22, 0.17]
            );
            for (j, key) in row.keys[start..start + 3].iter().enumerate() {
                let digit = (3 * i + j + 1) as u8;
                if board.kind == KeyboardKind::T9 {
                    let input = if digit == 1 {
                        KeyInput::Segment
                    } else {
                        KeyInput::T9Digit { digit }
                    };
                    assert_eq!(key.action, Some(KeyAction::Input(input)));
                    assert_eq!(key.alt, Some(digit.to_string()));
                } else {
                    assert_eq!(key.action, Some(KeyAction::symbol(&digit.to_string())));
                }
            }
        }
    }
    assert_eq!(t9.rows[2].keys[3].row_span, 2);
    assert_eq!(
        t9.rows[2].keys[3].action,
        Some(KeyAction::Input(KeyInput::Enter))
    );
    // T9 digit key 6 (mno) exposes ["6", "m", "n", "o"] on long-press.
    let key6_labels: Vec<_> = t9.rows[1].keys[2]
        .bubble
        .iter()
        .map(|b| b.label.as_str())
        .collect();
    assert_eq!(key6_labels, ["6", "m", "n", "o"]);
    assert_eq!(t9.rows[3].keys.len(), 4);
    assert_eq!(number.rows[1].keys[3].label, "@");
    assert_eq!(number.rows[2].keys[3].label, ".");
    assert_eq!(number.rows[3].keys.len(), 5);
}

#[test]
fn qwerty_bubbles_match_the_letter_and_swipe_action() {
    let prefs = LayoutPreferences::default();
    let board = build_qwerty(&prefs, HalfWidth, true);
    let mut alts = String::new();
    for (i, count) in [10, 9, 9].into_iter().enumerate() {
        let keys = &board.rows[i].keys;
        assert_eq!(keys.len(), count);
        for key in keys.iter().filter(|k| k.visual == KeyVisual::Normal) {
            assert_eq!(key.bubble.len(), 3);
            assert_eq!(key.bubble[0].label, key.label);
            assert_eq!(key.bubble[1].label, *key.alt.as_ref().unwrap());
            assert_eq!(key.bubble[2].label, key.label.to_uppercase());
            assert_eq!(key.swipe_up.as_ref(), Some(&key.bubble[1].action));
            alts.push_str(&key.bubble[1].label);
        }
    }
    assert_eq!(alts, "1234567890!@#$%&*()'/-_:;?");
    assert_eq!(board.rows[1].keys[7].swipe_up, Some(KeyAction::symbol("(")));
    assert_eq!(board.rows[1].keys[8].swipe_up, Some(KeyAction::symbol(")")));
}

#[test]
fn partial_preferences_preserve_defaults_and_multicharacter_entries() {
    let prefs: LayoutPreferences = serde_json::from_str(
        r#"{
        "qwerty_alt_symbols":{"q":"abc"},
        "t9_letter_groups":{"7":"PQRS"},
        "t9_sidebar_symbols":["……","？"],
        "number_sidebar_symbols":["？"]
    }"#,
    )
    .unwrap();
    let q = build_qwerty(&prefs, HalfWidth, false);
    assert_eq!(q.rows[0].keys[0].alt.as_deref(), Some("abc"));
    assert_eq!(q.rows[0].keys[1].alt.as_deref(), Some("2"));
    assert!(
        q.rows
            .iter()
            .flat_map(|r| &r.keys)
            .all(|k| k.bubble.is_empty())
    );
    let t9 = build_t9(&prefs, HalfWidth);
    assert_eq!(t9.rows[2].keys[0].label, "PQRS");
    assert_eq!(t9.rows[2].keys[2].label, "wxyz");
    let items = panel(&t9.rows[0].keys[0]);
    assert_eq!(items[0].label, "……");
    assert_eq!(items[1].label, "?");
    assert_eq!(panel(&build_number(&prefs).rows[0].keys[0])[0].label, "？");
}

#[test]
fn symbols_preserve_recents_and_category_order() {
    let recent = ["👩‍💻".to_string(), "——".to_string()];
    let board = build_symbol(&recent);
    let items = panel(&board.rows[0].keys[0]);
    let KeyVisual::SymbolGrid {
        columns: 5,
        visible_rows: 5,
        scrollable: true,
        categories,
    } = &board.rows[0].keys[1].visual
    else {
        panic!("expected symbol grid")
    };
    assert_eq!(categories.len(), 21);
    assert_eq!(categories[0].symbols, recent);
    assert_eq!(items.len(), categories.len());
    let names = "最近/中文/英文/数学/序号/括号/箭头/全角/单位/货币/拼音/注音/希腊/俄文/日文/韩文/框线/天气/星座/音乐/其他";
    for (index, name) in names.split('/').enumerate() {
        assert_eq!(categories[index].name, name);
        assert_eq!(items[index].label, name);
        assert_eq!(items[index].action, KeyAction::SelectCategory(index));
        assert!(index == 0 || categories[index].symbols.len() >= 25);
    }
    assert_eq!(board.rows[3].keys[0].label, "返回");
}

#[test]
fn bracket_catalog_is_paired_but_ascii_quotes_remain_literal() {
    let catalog = crate::symbols::categories(&[]);
    let (pairs, remainder) = catalog[5].symbols.as_chunks::<2>();
    assert!(remainder.is_empty());
    for [open, close] in pairs {
        assert_eq!(SymbolPair::close_for(open), Some(close.as_str()));
        assert_eq!(SymbolPair::close_for(close), None);
    }
    for quote in ["'", "\""] {
        assert_eq!(SymbolPair::close_for(quote), None);
        assert_eq!(
            KeyAction::symbol(quote),
            KeyAction::Input(KeyInput::CommitText { text: quote.into() })
        );
    }
}

#[test]
fn swipe_requires_distance_slop_and_direction() {
    use SwipeUpMath as S;
    assert_eq!(S::clamp_ratio(0.0), 0.4);
    assert_eq!(S::clamp_ratio(3.0), 1.5);
    assert_eq!(S::clamp_direction_tan(0.1), 0.5);
    assert_eq!(S::clamp_direction_tan(9.0), 4.0);
    assert_eq!(S::threshold(40.0, 0.5, 25.0), 25.0);
    let swipe = |dx, dy| S::is_swipe_up(dx, dy, 45.0, 1.0, 1.5, 8.0);
    assert!(swipe(30.0, 45.0));
    assert!(swipe(-30.0, 45.0));
    assert!(!swipe(0.0, 44.9));
    assert!(!swipe(0.0, -50.0));
    assert!(!swipe(-31.0, 45.0));
    assert!(!S::is_swipe_up(0.0, 15.0, 10.0, 0.4, 1.5, 8.0));
}

#[test]
fn top_row_bubble_stays_above_and_centered_symmetrically() {
    // Center key sits symmetrically centered directly over key_center.
    let mid = KeyBubbleGeometry::compute(165.0, 0.0, 70.0, 400.0, 1.0, 4);
    assert!(mid.body.bottom() < 0.0);
    assert_eq!(mid.body.height, KeyBubbleGeometry::BODY_HEIGHT_DP);
    near(mid.body.left + mid.body.width * 0.5, 200.0);
    assert!(!mid.reversed);
    assert_eq!(mid.default_index, 0);

    // 3-item Qwerty bubble selects middle slot (index 1) dead center over key.
    let q = KeyBubbleGeometry::compute(180.0, 0.0, 40.0, 400.0, 1.0, 3);
    near(q.body.left + q.body.width * 0.5, 200.0);
    assert_eq!(q.default_index, 1);

    // Right-edge key clamps smoothly inside screen margin without skewing outward.
    let right_b = KeyBubbleGeometry::compute(310.0, 0.0, 70.0, 400.0, 1.0, 4);
    assert!(right_b.body.bottom() < 0.0);
    assert!(right_b.body.right() <= 400.0 - KeyBubbleGeometry::SCREEN_MARGIN_DP + 1e-4);
}

#[test]
fn bubble_hit_testing_clamps_to_visible_choices() {
    let bubble = KeyBubbleGeometry::compute(150.0, 120.0, 60.0, 360.0, 1.0, 3);
    assert!(!bubble.reversed);
    assert_eq!(bubble.default_index, 1);
    assert_eq!(bubble.hit_index(-5.0), 0);
    assert_eq!(bubble.hit_index(bubble.body.left + bubble.padding + 10.0), 0);
    assert_eq!(bubble.hit_index(bubble.body.left + bubble.body.width * 0.5), 1);
    assert_eq!(bubble.hit_index(360.0), 2);
}

#[test]
fn nav_bar_is_symmetric_even_when_narrow() {
    use NavShortcutBarPlan as N;
    let height = N::bar_height_px(30.0, 2.0);
    assert_eq!(height, 60.0);
    assert_eq!(N::bottom_space_px(height, 44.0), 60.0);
    assert_eq!(N::bottom_space_px(height, 80.0), 80.0);
    for width in [0.0, 123.0, 224.0, 721.0] {
        let bar = N::geometry(width, height, 2.0);
        near(bar.left.width, bar.right.width);
        near(bar.left.right(), bar.cursor.left);
        near(bar.cursor.right(), bar.right.left);
        near(bar.right.right(), width);
        assert!(bar.cursor.width >= 0.0);
        near(bar.cursor.left + bar.cursor.width / 2.0, width / 2.0);
    }
}

#[test]
fn cursor_steps_count_complete_intervals_in_both_directions() {
    for (dx, steps) in [(11.9, 0), (12.0, 1), (29.0, 2)] {
        assert_eq!(NavShortcutBarPlan::cursor_steps(dx, 12.0), steps);
        assert_eq!(NavShortcutBarPlan::cursor_steps(-dx, 12.0), -steps);
    }
    assert_eq!(NavShortcutBarPlan::cursor_steps(30.0, 0.0), 0);
}

fn assert_contrast(palette: ThemePalette) {
    assert_ne!(palette.key_pressed, palette.keyboard_bg);
    for bg in [palette.key_bg, palette.function_key_bg, palette.key_pressed] {
        for text in [palette.key_text, palette.hint_text] {
            assert!(contrast_ratio(bg, text) >= 4.5, "{bg:08x} vs {text:08x}");
        }
    }
    assert!(contrast_ratio(palette.accent, palette.accent_text) >= 4.5);
}

#[test]
fn craft_and_classic_are_readable_in_both_modes() {
    assert_eq!(contrast_ratio(0xff000000, 0xffffffff), 21.0);
    for dark in [true, false] {
        let amber = ThemeStyle::Craft.palette(dark, 0);
        let cobalt = ThemePalette::craft(dark, CraftAccent::CrispCobalt);
        assert_eq!(amber.accent, 0xffd97724);
        assert_eq!(cobalt.accent, 0xff2b6cf6);
        assert_contrast(amber);
        assert_contrast(cobalt);
        assert_contrast(ThemeStyle::ClassicCrisp.palette(dark, 0));
    }
}

#[test]
fn dynamic_contrast_holds_even_at_opposite_seed_extremes() {
    // Each channel is monotone in the seed. Opposite endpoints bound the
    // closest possible ink and surface luminances across the entire gamut.
    for dark in [true, false] {
        let surface_seed = if dark { 0xffffff } else { 0 };
        let surface = ThemeStyle::Dynamic.palette(dark, surface_seed);
        let ink = ThemeStyle::Dynamic.palette(dark, !surface_seed);
        for bg in [surface.key_bg, surface.function_key_bg, surface.key_pressed] {
            for text in [ink.key_text, ink.hint_text] {
                assert!(contrast_ratio(bg, text) >= 4.5);
            }
        }
    }
}

#[test]
fn dynamic_tints_are_opaque_and_readable_across_rgb_space() {
    let channels = [0u32, 1, 32, 64, 96, 128, 160, 192, 224, 254, 255];
    for dark in [true, false] {
        let make = |seed| ThemeStyle::Dynamic.palette(dark, seed);
        assert_ne!(make(0xff0000).key_bg, make(0x00ff00).key_bg);
        assert_eq!(make(0x00123456), make(0xff123456));
        for r in channels {
            for g in channels {
                for b in channels {
                    let p = make((r << 16) | (g << 8) | b);
                    assert_contrast(p);
                    for color in [p.keyboard_bg, p.key_bg, p.key_pressed, p.accent] {
                        assert_eq!(color >> 24, 255);
                    }
                }
            }
        }
    }
}

#[test]
fn public_models_round_trip_through_json() {
    fn check<T: serde::Serialize + serde::de::DeserializeOwned + PartialEq + std::fmt::Debug>(
        value: T,
    ) {
        let json = serde_json::to_string(&value).unwrap();
        assert_eq!(serde_json::from_str::<T>(&json).unwrap(), value);
    }
    let prefs = LayoutPreferences::default();
    check(build_qwerty(&prefs, FullWidth, true));
    check(build_t9(&prefs, HalfWidth));
    check(build_number(&prefs));
    check(build_symbol(&["😊".into()]));
    check(prefs);
    check(ThemeStyle::Dynamic.palette(true, 0x123456));
    check(KeyBubbleGeometry::compute(10.0, 20.0, 30.0, 300.0, 2.0, 3));
    check(NavShortcutBarPlan::geometry(360.0, 48.0, 1.0));
    check(OrientationGeometry::portrait_default());
    check(OrientationGeometry::landscape_default());
}

#[test]
fn viewport_planner_clamps_docked_one_handed_and_floating_cards_inside_safe_bounds() {
    let portrait = ScreenMetrics {
        width_dp: 412.0,
        height_dp: 915.0,
        is_landscape: false,
        top_inset_dp: 32.0,
        bottom_inset_dp: 24.0,
        smallest_width_dp: 412.0,
    };

    // One-handed right-aligned portrait geometry stays strictly flush to right edge.
    let one_handed = OrientationGeometry {
        width_fraction: 0.82,
        horizontal_align: HorizontalAlign::Right,
        bottom_offset_dp: 20.0,
        height_dp: 360.0,
        ..OrientationGeometry::portrait_default()
    };
    let resolved = ViewportPlanner::resolve(one_handed, portrait);
    assert!(!resolved.floating);
    near(resolved.rect.width, 412.0 * 0.82);
    near(resolved.rect.right(), 412.0);
    near(resolved.rect.bottom(), 915.0 - 20.0);

    // Landscape auto-floating resolves adaptive card width and never overflows screen edges.
    let landscape = ScreenMetrics {
        width_dp: 915.0,
        height_dp: 412.0,
        is_landscape: true,
        top_inset_dp: 24.0,
        bottom_inset_dp: 16.0,
        smallest_width_dp: 412.0,
    };
    let floating_res = ViewportPlanner::resolve(OrientationGeometry::landscape_default(), landscape);
    assert!(floating_res.floating);
    assert!(floating_res.rect.width >= 340.0 && floating_res.rect.width <= 460.0);
    assert!(floating_res.rect.left >= OrientationGeometry::FLOATING_EDGE_MARGIN_DP - 1e-4);
    assert!(floating_res.rect.right() <= landscape.width_dp - OrientationGeometry::FLOATING_EDGE_MARGIN_DP + 1e-4);
    assert!(floating_res.rect.top >= landscape.top_inset_dp + OrientationGeometry::FLOATING_EDGE_MARGIN_DP - 1e-4);
    assert!(floating_res.rect.bottom() <= landscape.height_dp - landscape.bottom_inset_dp - OrientationGeometry::FLOATING_EDGE_MARGIN_DP + 1e-4);

    // Extreme drag attempts cannot push the floating keyboard off-screen.
    let dragged_out = ViewportPlanner::drag_floating(floating_res.rect, -9999.0, -9999.0, landscape);
    near(dragged_out.rect.left, OrientationGeometry::FLOATING_EDGE_MARGIN_DP);
    near(dragged_out.rect.top, landscape.top_inset_dp + OrientationGeometry::FLOATING_EDGE_MARGIN_DP);
    near(dragged_out.x_fraction, 0.0);
    near(dragged_out.y_fraction, 0.0);

    let dragged_far = ViewportPlanner::drag_floating(floating_res.rect, 9999.0, 9999.0, landscape);
    near(dragged_far.rect.right(), landscape.width_dp - OrientationGeometry::FLOATING_EDGE_MARGIN_DP);
    near(dragged_far.rect.bottom(), landscape.height_dp - landscape.bottom_inset_dp - OrientationGeometry::FLOATING_EDGE_MARGIN_DP);
    near(dragged_far.x_fraction, 1.0);
    near(dragged_far.y_fraction, 1.0);

    // Users may grow keyboard height well past legacy caps up to physical screen clearance.
    let tall = OrientationGeometry {
        height_dp: 720.0,
        ..OrientationGeometry::portrait_default()
    };
    let resolved_tall = ViewportPlanner::resolve(tall, portrait);
    near(resolved_tall.rect.height, 720.0);

    // One-tap redock override immediately exits floating even with landscape auto-floating on.
    let redocked = ViewportPlanner::resolve_with_override(
        OrientationGeometry::landscape_default(),
        landscape,
        true,
    );
    assert!(!redocked.floating);
    near(redocked.rect.width, landscape.width_dp);
}
