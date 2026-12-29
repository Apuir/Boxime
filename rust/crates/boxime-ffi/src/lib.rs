//! C ABI for Dart and JNI. See include/boxime_ffi.h for the ownership contract.
use boxime_core::EngineConfig;
use boxime_engine::{BoximeEngine, layout_spec, theme_palette};
use boxime_layout::{KeyBubbleGeometry, SwipeUpMath, ThemeStyle};
use serde::{Serialize, de::DeserializeOwned};
use serde_json::Value;
use std::{
    ffi::{CStr, CString, c_char},
    panic::{AssertUnwindSafe, catch_unwind},
    path::PathBuf,
    sync::{Mutex, MutexGuard},
};

pub struct BoximeHandle(Mutex<BoximeEngine>);

fn guard<T: Default>(f: impl FnOnce() -> Option<T>) -> T {
    catch_unwind(AssertUnwindSafe(f))
        .ok()
        .flatten()
        .unwrap_or_default()
}

unsafe fn engine<'a>(handle: *mut BoximeHandle) -> Option<MutexGuard<'a, BoximeEngine>> {
    unsafe { handle.as_ref() }?.0.lock().ok()
}

unsafe fn parse<T: DeserializeOwned>(s: *const c_char) -> Option<T> {
    if s.is_null() {
        return None;
    }
    serde_json::from_str(unsafe { CStr::from_ptr(s) }.to_str().ok()?).ok()
}

unsafe fn optional<T: DeserializeOwned + Default>(s: *const c_char) -> Option<T> {
    if s.is_null() {
        Some(T::default())
    } else {
        unsafe { parse(s) }
    }
}

unsafe fn path(s: *const c_char) -> Option<Option<PathBuf>> {
    if s.is_null() {
        return Some(None);
    }
    let value = unsafe { CStr::from_ptr(s) }.to_str().ok()?;
    Some((!value.is_empty()).then(|| PathBuf::from(value)))
}

fn json(value: impl Serialize) -> Option<*mut c_char> {
    Some(
        CString::new(serde_json::to_vec(&value).ok()?)
            .ok()?
            .into_raw(),
    )
}

// The core config has no serde defaults. Preserve omitted nested fuzzy flags.
fn config(patch: Value) -> Option<EngineConfig> {
    let mut base = serde_json::to_value(EngineConfig::default()).ok()?;
    for (key, value) in patch.as_object()? {
        let field = base.get_mut(key)?;
        if let Some(fields) = field.as_object_mut() {
            for (name, flag) in value.as_object()? {
                *fields.get_mut(name)? = flag.clone();
            }
        } else {
            *field = value.clone();
        }
    }
    serde_json::from_value(base).ok()
}

/// # Safety
/// Non-null strings must be readable through their NUL terminator.
/// Mapped lexicon and LM files must remain immutable until destruction.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_create(
    config_json: *const c_char,
    lexicon_path: *const c_char,
    lm_path: *const c_char,
    user_db_path: *const c_char,
    rime_shared_dir: *const c_char,
    rime_user_dir: *const c_char,
) -> *mut BoximeHandle {
    guard(|| unsafe {
        let cfg = if config_json.is_null() {
            EngineConfig::default()
        } else {
            config(parse(config_json)?)?
        };
        let engine = BoximeEngine::open(
            cfg,
            path(lexicon_path)?.as_deref(),
            path(lm_path)?.as_deref(),
            path(user_db_path)?.as_deref(),
            path(rime_shared_dir)?.as_deref(),
            path(rime_user_dir)?.as_deref(),
        )
        .ok()?;
        Some(Box::into_raw(Box::new(BoximeHandle(Mutex::new(engine)))))
    })
}

/// # Safety
/// The handle must be null or a live, exclusively owned result of create.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_destroy(handle: *mut BoximeHandle) {
    guard(|| {
        if !handle.is_null() {
            drop(unsafe { Box::from_raw(handle) });
        }
        Some(())
    })
}

/// # Safety
/// Non-null arguments must be a live handle and a readable C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_set_mode(
    handle: *mut BoximeHandle,
    mode_json: *const c_char,
) -> *mut c_char {
    guard(|| unsafe { json(engine(handle)?.set_mode(parse(mode_json)?)) })
}

/// # Safety
/// Non-null arguments must be a live handle and a readable C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_handle_input(
    handle: *mut BoximeHandle,
    input_json: *const c_char,
) -> *mut c_char {
    guard(|| unsafe { json(engine(handle)?.handle_input(parse(input_json)?)) })
}

/// # Safety
/// A non-null handle must remain live throughout the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_poll_ai(handle: *mut BoximeHandle) -> *mut c_char {
    guard(|| unsafe { json(engine(handle)?.poll_ai_frame()?) })
}

/// # Safety
/// A non-null handle must remain live throughout the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_reset_learning(handle: *mut BoximeHandle) -> bool {
    guard(|| unsafe { Some(engine(handle)?.reset_user_learning().is_ok()) })
}

/// # Safety
/// Non-null strings must be readable through their NUL terminator.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_layout_build(
    kind_json: *const c_char,
    prefs_json: *const c_char,
    punct_json: *const c_char,
) -> *mut c_char {
    guard(|| unsafe {
        json(layout_spec(
            parse(kind_json)?,
            &optional(prefs_json)?,
            optional(punct_json)?,
        ))
    })
}

/// # Safety
/// A non-null style must be readable through its NUL terminator.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_theme_palette(
    style_json: *const c_char,
    dark: bool,
    seed_argb: u32,
) -> *mut c_char {
    guard(|| unsafe {
        json(theme_palette(
            parse::<ThemeStyle>(style_json)?,
            dark,
            seed_argb,
        ))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn boxime_bubble_geometry(
    host_width: i32,
    key_left: f32,
    key_top: f32,
    key_right: f32,
    key_bottom: f32,
    per_item_width: f32,
    item_count: u32,
    body_height: f32,
    screen_margin: f32,
    corner_radius: f32,
) -> *mut c_char {
    guard(|| {
        if host_width <= 0
            || key_right <= key_left
            || key_bottom <= key_top
            || per_item_width <= 0.
            || body_height <= 0.
            || screen_margin < 0.
            || corner_radius < 0.
            || ![
                key_left,
                key_top,
                key_right,
                key_bottom,
                per_item_width,
                body_height,
                screen_margin,
                corner_radius,
            ]
            .into_iter()
            .all(f32::is_finite)
        {
            return None;
        }
        let host = host_width as f32;
        let key_width = key_right - key_left;
        let density = body_height / KeyBubbleGeometry::BODY_HEIGHT_DP;
        let mut bubble = KeyBubbleGeometry::compute(
            key_left,
            key_top,
            key_width,
            host,
            density,
            item_count as usize,
        );
        // The ABI supplies independent pixel metrics, including rounded corners.
        let margin = screen_margin.min(host * 0.5);
        let available = host - margin * 2.;
        let width = (key_width * KeyBubbleGeometry::BODY_TO_KEY_WIDTH_RATIO)
            .max(per_item_width * bubble.item_count as f32)
            .min(available);
        let center = key_left + key_width * 0.5;
        let left = margin + (center - width * 0.5 - margin).clamp(0., available - width);
        let radius = corner_radius.min(body_height * 0.5).min(width * 0.5);
        let half = (key_top - bubble.body.top - bubble.body.height)
            .max(0.)
            .min(width * 0.5 - radius);
        let inset = half + radius;
        bubble.body.left = left;
        bubble.body.width = width;
        bubble.pointer_half_width = half;
        bubble.pointer_x =
            left + inset + (center - left - inset).clamp(0., (width - inset * 2.).max(0.));
        if !bubble.body.top.is_finite() {
            return None;
        }
        json(bubble)
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn boxime_is_swipe_up(
    dx: f32,
    dy: f32,
    key_height: f32,
    ratio: f32,
    direction_tan: f32,
    touch_slop: f32,
) -> bool {
    guard(|| {
        Some(SwipeUpMath::is_swipe_up(
            dx,
            dy,
            key_height,
            ratio,
            direction_tan,
            touch_slop,
        ))
    })
}

/// # Safety
/// Pass null or an unmodified JSON buffer returned by this library exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_string_free(ptr: *mut c_char) {
    guard(|| {
        if !ptr.is_null() {
            drop(unsafe { CString::from_raw(ptr) });
        }
        Some(())
    })
}
