//! C ABI for Dart and JNI. See include/boxime_ffi.h for the ownership contract.
mod scheme;
mod strokes;

use boxime_core::EngineConfig;
use boxime_engine::{BoximeEngine, layout_spec, theme_palette};
use boxime_layout::{KeyBubbleGeometry, SwipeUpMath, ThemeStyle};
use boxime_lexicon::LexiconBuilder;
use serde::{Serialize, de::DeserializeOwned};
use serde_json::{Value, json as json_value};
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
/// Non-null arguments must be a live handle and a readable JSON patch string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_update_config(
    handle: *mut BoximeHandle,
    config_json: *const c_char,
) -> bool {
    guard(|| unsafe {
        let cfg = if config_json.is_null() {
            EngineConfig::default()
        } else {
            config(parse(config_json)?)?
        };
        Some(engine(handle)?.update_config(cfg).is_ok())
    })
}

/// # Safety
/// Non-null arguments must be a live handle and optional readable C strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_reload_lexicon(
    handle: *mut BoximeHandle,
    lexicon_path: *const c_char,
    emoji_map_path: *const c_char,
) -> bool {
    guard(|| unsafe {
        let lex = path(lexicon_path)?;
        let emoji = path(emoji_map_path)?;
        Some(
            engine(handle)?
                .reload_lexicon(lex.as_deref(), emoji.as_deref())
                .is_ok(),
        )
    })
}

/// Compiles all Rime `.dict.yaml` files inside `source_dir` into an
/// atomic `.bxlex` binary at `out_bxlex_path`. Returns a JSON summary object.
/// # Safety
/// Both pointers must be non-null NUL-terminated UTF-8 paths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_lexicon_compile_dir(
    source_dir: *const c_char,
    out_bxlex_path: *const c_char,
) -> *mut c_char {
    unsafe { boxime_lexicon_compile_schema(source_dir, std::ptr::null(), out_bxlex_path) }
}

/// Compiles Rime dictionaries for an optional `schema_id` inside `source_dir`
/// (following `translator/dictionary` and `import_tables`, or falling back to
/// all `*.dict.yaml`) into an atomic `.bxlex` binary at `out_bxlex_path`.
/// # Safety
/// `source_dir` and `out_bxlex_path` must be non-null NUL-terminated UTF-8 paths;
/// `schema_id` may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_lexicon_compile_schema(
    source_dir: *const c_char,
    schema_id: *const c_char,
    out_bxlex_path: *const c_char,
) -> *mut c_char {
    guard(|| unsafe {
        let Some(src) = path(source_dir)? else {
            return json(json_value!({"ok": false, "error": "missing source_dir"}));
        };
        let Some(dst) = path(out_bxlex_path)? else {
            return json(json_value!({"ok": false, "error": "missing out_bxlex_path"}));
        };
        let sid = if schema_id.is_null() {
            None
        } else {
            CStr::from_ptr(schema_id)
                .to_str()
                .ok()
                .map(str::trim)
                .filter(|s| !s.is_empty())
        };
        let mut builder = LexiconBuilder::new();
        let entries = match builder.load_schema_dir(&src, sid) {
            Ok(n) => n,
            Err(e) => {
                return json(json_value!({"ok": false, "error": e.to_string()}));
            }
        };
        if entries == 0 {
            return json(json_value!({
                "ok": false,
                "error": "未找到可编译的 .dict.yaml 词库文件"
            }));
        }
        let bytes = match builder.build() {
            Ok(b) => b,
            Err(e) => {
                return json(json_value!({"ok": false, "error": e.to_string()}));
            }
        };
        if let Some(parent) = dst.parent()
            && let Err(e) = std::fs::create_dir_all(parent)
        {
            return json(json_value!({"ok": false, "error": e.to_string()}));
        }
        if let Err(e) = scheme::install(&dst, &bytes) {
            return json(json_value!({"ok": false, "error": e.to_string()}));
        }
        json(json_value!({
            "ok": true,
            "entries": entries,
            "bytes": bytes.len(),
        }))
    })
}

/// # Safety
/// Non-null arguments must be a live handle and readable C strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_attach_ai(
    handle: *mut BoximeHandle,
    model_dir: *const c_char,
    ort_lib_path: *const c_char,
) -> bool {
    guard(|| unsafe {
        let dir = path(model_dir)??;
        let ort = path(ort_lib_path)?;
        engine(handle)?.attach_ai_model_async(dir, ort);
        Some(true)
    })
}

/// # Safety
/// The handle must be live. Non-null strings must be NUL-terminated UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_replace_models(
    handle: *mut BoximeHandle,
    model_dir: *const c_char,
    lm: *const c_char,
    ort: *const c_char,
) -> bool {
    guard(|| unsafe {
        engine(handle)?.replace_models(path(model_dir)?, path(lm)?, path(ort)?);
        Some(true)
    })
}

/// # Safety
/// The caller must keep the staged directory descriptor open and immutable.
#[cfg(any(target_os = "android", all(test, target_os = "linux")))]
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_boxime_ime_ModelPackages_validateDirectory(
    _env: *mut std::ffi::c_void,
    _instance: *mut std::ffi::c_void,
    fd: i32,
) -> u8 {
    guard(|| {
        let root = PathBuf::from(format!("/proc/self/fd/{fd}"));
        Some(u8::from(
            fd >= 0 && root.is_dir() && BoximeEngine::validate_model_dir(&root),
        ))
    })
}

/// # Safety
/// A non-null handle must remain live throughout the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_ai_status(handle: *mut BoximeHandle) -> *mut c_char {
    guard(|| unsafe { json(engine(handle)?.ai_status()) })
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
        let scale = body_height / KeyBubbleGeometry::BODY_HEIGHT_DP;
        let bubble = KeyBubbleGeometry::compute_with_metrics(
            key_left,
            key_top,
            key_width,
            host,
            per_item_width,
            body_height,
            KeyBubbleGeometry::PADDING_DP * scale,
            KeyBubbleGeometry::GAP_DP * scale,
            screen_margin,
            item_count as usize,
        );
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

/// # Safety
/// The handle must be live and the command must be a readable JSON string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_words(
    handle: *mut BoximeHandle,
    command: *const c_char,
) -> *mut c_char {
    guard(|| unsafe {
        let mut e = engine(handle)?;
        match e.manage_words(parse(command)?) {
            Ok(data) => json(
                json_value!({"entries":data.entries,"preferences":data.preferences,"snapshot":e.snapshot()}),
            ),
            Err(_) => json(json_value!({"error":"个人词库操作失败，请检查编码或存储空间"})),
        }
    })
}

/// # Safety
/// The handle must be live and the request valid NUL-terminated UTF-8.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_engine_reselect(
    handle: *mut BoximeHandle,
    request: *const c_char,
) -> *mut c_char {
    guard(|| unsafe {
        let mut engine = engine(handle)?;
        let req: Value = parse(request)?;
        let generation = req.get("generation")?.as_u64()?;
        let index = req.get("index").and_then(Value::as_u64).map(|i| i as usize);
        if let Some(text) = req.get("replacement").and_then(Value::as_str) {
            return engine
                .finish_replacement(generation, index, text)
                .then(|| json(engine.snapshot()))
                .flatten();
        }
        json(engine.replacements(generation, index)?)
    })
}

/// # Safety
/// The argument must point to a readable NUL-terminated JSON request.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_convert(request: *const c_char) -> *mut c_char {
    #[derive(serde::Deserialize)]
    struct Conversion {
        raw: String,
        local: [i32; 6],
    }
    guard(|| unsafe {
        let args: Conversion = parse(request)?;
        let values = boxime_engine::conversion::convert_at(&args.raw, args.local);
        json(json_value!({"values":values}))
    })
}

#[cfg(all(test, target_os = "linux"))]
#[test]
fn model_install_validates_fd_and_unload_supersedes_pending_load() {
    use std::os::fd::AsRawFd;
    use std::{fs, ptr::null_mut, thread, time::Duration};
    let path = std::env::temp_dir().join(format!("boxime-validate-{}", std::process::id()));
    fs::create_dir(&path).unwrap();
    let dir = fs::File::open(&path).unwrap();
    let verify = || unsafe {
        Java_com_boxime_ime_ModelPackages_validateDirectory(null_mut(), null_mut(), dir.as_raw_fd())
    };
    assert_eq!(verify(), 0);
    let lm = path.join("daily.bxlm");
    fs::write(&lm, b"invalid").unwrap();
    assert_eq!(verify(), 0);
    let mut header = [0; 24];
    header[..5].copy_from_slice(b"BXLM\x01");
    fs::write(&lm, header).unwrap();
    assert_eq!(verify(), 1);
    let mut engine = BoximeEngine::new(Default::default(), None, None, None).unwrap();
    engine.replace_models(None, Some(lm), None);
    for _ in 0..100 {
        if engine.ai_status().state != "loading" {
            break;
        }
        thread::sleep(Duration::from_millis(5));
    }
    assert!(engine.ai_status().has_static_lm);
    fs::write(path.join("manifest.json"), b"{}").unwrap();
    assert_eq!(verify(), 0);
    engine.replace_models(Some(path.clone()), None, None);
    engine.replace_models(None, None, None);
    thread::sleep(Duration::from_millis(50));
    assert_eq!(engine.ai_status().state, "idle");
    assert!(!engine.ai_status().has_static_lm);
    fs::remove_dir_all(path).unwrap();
}
