use boxime_core::{EngineSnapshot, InputMode};
use boxime_ffi::*;
use boxime_layout::{KeyBubbleGeometry, KeyboardSpec, ThemePalette};
use std::{
    ffi::{CStr, c_char},
    ptr::{null, null_mut},
};

unsafe fn take<T: serde::de::DeserializeOwned>(p: *mut c_char) -> T {
    assert!(!p.is_null());
    let data = unsafe { CStr::from_ptr(p) }.to_bytes().to_vec();
    unsafe { boxime_string_free(p) };
    serde_json::from_slice(&data).unwrap()
}

#[test]
fn engine_json_roundtrip() {
    unsafe {
        let h = boxime_engine_create(
            c"{\"npu_enabled\":false,\"fuzzy\":{\"n_l\":false}}".as_ptr(),
            null(),
            null(),
            null(),
            null(),
            null(),
        );
        assert!(!h.is_null());
        let mode: EngineSnapshot = take(boxime_engine_set_mode(
            h,
            c"{\"type\":\"english\"}".as_ptr(),
        ));
        assert_eq!(mode.mode, InputMode::English);
        let frame: EngineSnapshot = take(boxime_engine_handle_input(
            h,
            c"{\"kind\":\"char\",\"ch\":\"H\"}".as_ptr(),
        ));
        assert_eq!(frame.candidates[0].text, "H");
        assert_eq!(frame.generation, mode.generation.next());
        let commit: EngineSnapshot = take(boxime_engine_handle_input(
            h,
            c"{\"kind\":\"space\"}".as_ptr(),
        ));
        assert_eq!(commit.committed_text.as_deref(), Some("H "));
        assert!(commit.raw_input.is_empty() && commit.preedit.is_empty());
        let f: EngineSnapshot = take(boxime_engine_handle_input(
            h,
            c"{\"kind\":\"commit_text\",\"text\":\"你好\"}".as_ptr(),
        ));
        assert_eq!(f.committed_text.as_deref(), Some("你好"));
        assert!(boxime_engine_poll_ai(h).is_null());
        assert!(boxime_engine_reset_learning(h));
        boxime_engine_destroy(h);
    }
}

#[test]
fn rejects_invalid_inputs_and_accepts_null_cleanup() {
    unsafe {
        let bad = c"\xff".as_ptr();
        assert!(boxime_engine_create(null(), bad, null(), null(), null(), null()).is_null());
        assert!(
            boxime_engine_create(c"[]".as_ptr(), null(), null(), null(), null(), null()).is_null()
        );
        let h = boxime_engine_create(null(), null(), null(), null(), null(), null());
        assert!(!h.is_null());
        for s in [bad, null(), c"???".as_ptr()] {
            assert!(boxime_engine_handle_input(h, s).is_null());
            assert!(boxime_engine_set_mode(h, s).is_null());
            assert!(boxime_layout_build(s, null(), null()).is_null());
            assert!(boxime_theme_palette(s, false, 0).is_null());
        }
        assert!(boxime_engine_poll_ai(null_mut()).is_null());
        assert!(!boxime_engine_reset_learning(null_mut()));
        boxime_engine_destroy(h);
        boxime_engine_destroy(null_mut());
        boxime_string_free(null_mut());
    }
}

#[test]
fn layout_palette_and_gesture_contract() {
    unsafe {
        let layout: KeyboardSpec = take(boxime_layout_build(
            c"\"t9\"".as_ptr(),
            null(),
            c"\"full_width\"".as_ptr(),
        ));
        assert!(!layout.rows.is_empty());
        let palette: ThemePalette = take(boxime_theme_palette(c"\"craft\"".as_ptr(), true, 0));
        assert_ne!(palette.key_bg, palette.key_text);
        let b: KeyBubbleGeometry = take(boxime_bubble_geometry(
            320, 270., 80., 320., 120., 50., 4, 48., 8., 5.,
        ));
        assert!(!b.reversed);
        assert_eq!(b.default_index, 0);
        assert!((b.body.width - 210.).abs() < 1e-3);
        assert!((b.body.right() - 312.).abs() < 1e-3);
        assert_eq!(b.pointer_y, 80.);
        assert!(boxime_bubble_geometry(320, f32::NAN, 0., 20., 30., 40., 3, 42., 2., 3.).is_null());
        assert!(boxime_is_swipe_up(1., 80., 50., 1., 1.5, 4.));
        assert!(!boxime_is_swipe_up(100., 80., 50., 1., 1.5, 4.));
    }
}

#[test]
fn password_policy_crosses_ffi() {
    unsafe {
        let h = boxime_engine_create(null(), null(), null(), null(), null(), null());
        let _: EngineSnapshot = take(boxime_engine_handle_input(
            h,
            c"{\"kind\":\"begin_session\",\"privacy\":\"password\"}".as_ptr(),
        ));
        let f: EngineSnapshot = take(boxime_engine_handle_input(
            h,
            c"{\"kind\":\"char\",\"ch\":\"x\"}".as_ptr(),
        ));
        assert_eq!(f.committed_text.as_deref(), Some("x"));
        assert!(f.preedit.is_empty() && f.candidates.is_empty());
        boxime_engine_destroy(h);
    }
}

#[test]
fn manage_personal_words_uses_live_engine() {
    unsafe {
        let h = boxime_engine_create(null(), null(), null(), null(), null(), null());
        let result: serde_json::Value = take(boxime_engine_words(h, c"{\"action\":\"save\",\"entry\":{\"word\":\"测试\",\"code\":\"ce shi\",\"pinned\":true}}".as_ptr()));
        assert_eq!(result["entries"][0]["code"], "ce'shi");
        let cleared: serde_json::Value = take(boxime_engine_words(
            h,
            c"{\"action\":\"forget\",\"words\":[\"测试\"]}".as_ptr(),
        ));
        assert_eq!(cleared["entries"], serde_json::json!([]));
        boxime_engine_destroy(h);
    }
}
