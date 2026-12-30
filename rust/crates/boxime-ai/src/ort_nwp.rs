//! Clean-room ONNX Runtime C-API session adapter for static-bucket BoximeLM
//! next-word prediction and candidate rescoring (QNN HTP v81 -> XNNPACK INT8 -> CPU).
use crate::{AiBackend, BackendInfo, ModelManifest, Provider, QnnHtpConfig};
use boxime_core::{BoximeError, BoximeResult};
use libloading::Library;
use serde::Deserialize;
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char, c_int, c_void},
    fs::File,
    path::{Path, PathBuf},
    ptr,
};

const ORT_API_VERSION: u32 = 16;
const ORT_LOGGING_LEVEL_ERROR: c_int = 3;
const ORT_ENABLE_ALL: c_int = 99;
const ORT_ARENA_ALLOCATOR: c_int = 1;
const ORT_MEM_TYPE_DEFAULT: c_int = 0;
const ONNX_TENSOR_FLOAT: c_int = 1;
const ONNX_TENSOR_INT32: c_int = 6;

const P_MAX: usize = 128;
const KV_LAYERS: usize = 8;
const KV_HEADS: usize = 2;
const HEAD_DIM: usize = 64;
const KV_TENSOR_LEN: usize = KV_HEADS * P_MAX * HEAD_DIM; // 16,384 floats
const KV_COUNT: usize = KV_LAYERS * 2; // 16 tensors
const PAD_ID: i32 = 0;
const UNK_ID: i32 = 1;

fn err(msg: impl ToString) -> BoximeError {
    BoximeError::Ai(msg.to_string())
}

type Status = *mut c_void;
type OrtEnv = *mut c_void;
type OrtSession = *mut c_void;
type OrtSessionOptions = *mut c_void;
type OrtMemoryInfo = *mut c_void;
type OrtValue = *mut c_void;
type OrtRunOptions = *mut c_void;

#[repr(C)]
struct OrtApiBase {
    get_api: unsafe extern "C" fn(u32) -> *const OrtApi,
    get_version_string: unsafe extern "C" fn() -> *const c_char,
}

/// Verified vtable prefix of `struct OrtApi` (ORT API v16+, slots 0..=216).
#[repr(C)]
struct OrtApi {
    _0_create_status: *const c_void,
    _1_get_error_code: *const c_void,
    get_error_message: unsafe extern "C" fn(Status) -> *const c_char,
    create_env: unsafe extern "C" fn(c_int, *const c_char, *mut OrtEnv) -> Status,
    _4_to_6: [*const c_void; 3],
    create_session: unsafe extern "C" fn(
        OrtEnv,
        *const c_char,
        OrtSessionOptions,
        *mut OrtSession,
    ) -> Status,
    _8_create_session_from_array: *const c_void,
    run: unsafe extern "C" fn(
        OrtSession,
        OrtRunOptions,
        *const *const c_char,
        *const OrtValue,
        usize,
        *const *const c_char,
        usize,
        *mut OrtValue,
    ) -> Status,
    create_session_options: unsafe extern "C" fn(*mut OrtSessionOptions) -> Status,
    _11_to_22: [*const c_void; 12],
    set_graph_opt_level: unsafe extern "C" fn(OrtSessionOptions, c_int) -> Status,
    set_intra_op_num_threads: unsafe extern "C" fn(OrtSessionOptions, c_int) -> Status,
    _25_to_48: [*const c_void; 24],
    create_tensor_with_data: unsafe extern "C" fn(
        OrtMemoryInfo,
        *mut c_void,
        usize,
        *const i64,
        usize,
        c_int,
        *mut OrtValue,
    ) -> Status,
    _50_is_tensor: *const c_void,
    get_tensor_mutable_data: unsafe extern "C" fn(OrtValue, *mut *mut c_void) -> Status,
    _52_to_68: [*const c_void; 17],
    create_cpu_memory_info: unsafe extern "C" fn(c_int, c_int, *mut OrtMemoryInfo) -> Status,
    _70_to_91: [*const c_void; 22],
    release_env: unsafe extern "C" fn(OrtEnv),
    release_status: unsafe extern "C" fn(Status),
    release_memory_info: unsafe extern "C" fn(OrtMemoryInfo),
    release_session: unsafe extern "C" fn(OrtSession),
    release_value: unsafe extern "C" fn(OrtValue),
    _97_to_99: [*const c_void; 3],
    release_session_options: unsafe extern "C" fn(OrtSessionOptions),
    _101_to_124: [*const c_void; 24],
    get_available_providers: unsafe extern "C" fn(*mut *mut *mut c_char, *mut c_int) -> Status,
    release_available_providers: unsafe extern "C" fn(*mut *mut c_char, c_int) -> Status,
    _127_to_129: [*const c_void; 3],
    add_session_config_entry:
        unsafe extern "C" fn(OrtSessionOptions, *const c_char, *const c_char) -> Status,
    _131_to_215: [*const c_void; 85],
    append_execution_provider: unsafe extern "C" fn(
        OrtSessionOptions,
        *const c_char,
        *const *const c_char,
        *const *const c_char,
        usize,
    ) -> Status,
}

unsafe fn check_status(api: &OrtApi, status: Status, context: &str) -> BoximeResult<()> {
    if status.is_null() {
        return Ok(());
    }
    let msg = unsafe { (api.get_error_message)(status) };
    let text = if msg.is_null() {
        "unknown ORT error".to_string()
    } else {
        unsafe { CStr::from_ptr(msg) }.to_string_lossy().into_owned()
    };
    unsafe { (api.release_status)(status) };
    Err(err(format!("{context}: {text}")))
}

#[derive(Deserialize)]
struct BucketEntry {
    qnn: crate::ModelFile,
    xnnpack: crate::ModelFile,
}

struct OrtSessionHandle {
    ptr: OrtSession,
    api: *const OrtApi,
}

impl Drop for OrtSessionHandle {
    fn drop(&mut self) {
        if !self.ptr.is_null() {
            unsafe { ((*self.api).release_session)(self.ptr) };
        }
    }
}

fn is_cjk(ch: char) -> bool {
    matches!(
        ch as u32,
        0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF
    )
}

pub struct VocabTokenizer {
    vocab: Vec<String>,
    lookup: HashMap<String, i32>,
    predictable: Vec<bool>,
    max_word_chars: usize,
}

impl VocabTokenizer {
    pub fn load(path: &Path) -> BoximeResult<Self> {
        let vocab: Vec<String> = serde_json::from_reader(File::open(path)?).map_err(err)?;
        if vocab.len() < 4 {
            return Err(err("empty or invalid vocab.json"));
        }
        let mut lookup = HashMap::with_capacity(vocab.len());
        let mut predictable = Vec::with_capacity(vocab.len());
        let mut max_word_chars = 1usize;
        for (i, token) in vocab.iter().enumerate() {
            lookup.insert(token.clone(), i as i32);
            let char_len = token.chars().count();
            if char_len <= 8 {
                max_word_chars = max_word_chars.max(char_len);
            }
            let ok = i > UNK_ID as usize
                && !token.is_empty()
                && char_len <= 6
                && token.chars().all(is_cjk);
            predictable.push(ok);
        }
        Ok(Self {
            vocab,
            lookup,
            predictable,
            max_word_chars,
        })
    }

    pub fn vocab_size(&self) -> usize {
        self.vocab.len()
    }

    pub fn lookup_exact(&self, word: &str) -> Option<i32> {
        self.lookup.get(word).copied()
    }

    pub fn tokenize(&self, text: &str) -> Vec<i32> {
        let mut ids = Vec::new();
        for piece in text.split_whitespace() {
            if let Some(&id) = self.lookup.get(piece) {
                ids.push(id);
                continue;
            }
            let chars: Vec<char> = piece.chars().collect();
            let mut i = 0;
            while i < chars.len() {
                let max_l = self.max_word_chars.min(chars.len() - i);
                let mut matched = None;
                for l in (1..=max_l).rev() {
                    let candidate: String = chars[i..i + l].iter().collect();
                    if let Some(&id) = self.lookup.get(&candidate) {
                        matched = Some((id, l));
                        break;
                    }
                }
                if let Some((id, l)) = matched {
                    ids.push(id);
                    i += l;
                } else {
                    ids.push(UNK_ID);
                    i += 1;
                }
            }
        }
        ids
    }
}

pub struct BoximeLmBackend {
    _library: Library,
    api: *const OrtApi,
    env: OrtEnv,
    mem_info: OrtMemoryInfo,
    s1: OrtSessionHandle,
    s32: Option<OrtSessionHandle>,
    dir: PathBuf,
    config: QnnHtpConfig,
    tokenizer: VocabTokenizer,
    info: BackendInfo,
    provider_used: Provider,
    xnnpack_fallback_available: bool,
    providers: Vec<String>,
    _input_names_c: Vec<CString>,
    _output_names_c: Vec<CString>,
    input_ptrs: Vec<*const c_char>,
    output_ptrs: Vec<*const c_char>,
    kv_cache: Vec<Vec<f32>>,
    cached_tokens: Vec<i32>,
    last_logits: Vec<f32>,
}

// SAFETY: `BoximeLmBackend` is exclusively owned by the single `AiWorker` thread
// after creation; raw ORT handles are never shared across threads concurrently.
unsafe impl Send for BoximeLmBackend {}

impl Drop for BoximeLmBackend {
    fn drop(&mut self) {
        // Sessions drop via field drop order, then release mem_info and env.
        unsafe {
            if !self.mem_info.is_null() {
                ((*self.api).release_memory_info)(self.mem_info);
                self.mem_info = ptr::null_mut();
            }
            if !self.env.is_null() {
                ((*self.api).release_env)(self.env);
                self.env = ptr::null_mut();
            }
        }
    }
}

impl BoximeLmBackend {
    /// Load and verify `BoximeLM-25M` from `dir` (pushed externally, never bundled in APK).
    /// Automatically selects `QNNExecutionProvider` (Hexagon v81) -> `XnnpackExecutionProvider`
    /// -> `CPUExecutionProvider`.
    pub fn open(
        dir: &Path,
        ort_library: Option<&Path>,
        config: QnnHtpConfig,
    ) -> BoximeResult<Self> {
        let manifest = ModelManifest::load(dir, &config)?;
        let tokenizer = VocabTokenizer::load(&dir.join("vocab.json"))?;

        let buckets: Option<HashMap<String, BucketEntry>> = File::open(dir.join("buckets.json"))
            .ok()
            .and_then(|f| serde_json::from_reader(f).ok());

        let lib_path = ort_library.unwrap_or_else(|| Path::new("libonnxruntime.so"));
        let library = unsafe { Library::new(lib_path) }.map_err(err)?;
        let api_ptr: *const OrtApi = unsafe {
            let get_base = library
                .get::<unsafe extern "C" fn() -> *const OrtApiBase>(b"OrtGetApiBase\0")
                .map_err(err)?;
            let base = get_base()
                .as_ref()
                .ok_or_else(|| err("null OrtApiBase"))?;
            let api = (base.get_api)(ORT_API_VERSION);
            if api.is_null() {
                return Err(err("ORT API 16 unavailable"));
            }
            api
        };
        let api = unsafe { &*api_ptr };

        let providers = unsafe { Self::enumerate_providers(api)? };
        let mut env: OrtEnv = ptr::null_mut();
        let log_id = CString::new("boxime-nwp").unwrap();
        unsafe {
            check_status(
                api,
                (api.create_env)(ORT_LOGGING_LEVEL_ERROR, log_id.as_ptr(), &mut env),
                "CreateEnv",
            )?;
        }
        let mut mem_info: OrtMemoryInfo = ptr::null_mut();
        if let Err(e) = unsafe {
            check_status(
                api,
                (api.create_cpu_memory_info)(
                    ORT_ARENA_ALLOCATOR,
                    ORT_MEM_TYPE_DEFAULT,
                    &mut mem_info,
                ),
                "CreateCpuMemoryInfo",
            )
        } {
            unsafe { (api.release_env)(env) };
            return Err(e);
        }

        let qnn_s1 = dir.join(&manifest.qnn.file);
        let qnn_s32 = buckets
            .as_ref()
            .and_then(|b| b.get("32"))
            .map(|e| dir.join(&e.qnn.file))
            .filter(|p| p.is_file());
        let cpu_s1 = manifest
            .xnnpack
            .as_ref()
            .map(|m| dir.join(&m.file))
            .unwrap_or_else(|| dir.join("cpu_s1.onnx"));
        let cpu_s32 = buckets
            .as_ref()
            .and_then(|b| b.get("32"))
            .map(|e| dir.join(&e.xnnpack.file))
            .filter(|p| p.is_file());

        let has_qnn = providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("QNNExecutionProvider"));
        let has_xnnpack = providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("XnnpackExecutionProvider"));

        let (backend_name, provider_used, s1, s32, xnnpack_fallback_available) = if has_qnn {
            match Self::create_session(api_ptr, env, &qnn_s1, Some(Provider::QnnHtp), &config, dir)
            {
                Ok(s1_qnn) => {
                    let s32_qnn = qnn_s32.as_deref().and_then(|p| {
                        Self::create_session(api_ptr, env, p, Some(Provider::QnnHtp), &config, dir)
                            .ok()
                    });
                    (
                        "QNN HTP v81".to_string(),
                        Provider::QnnHtp,
                        s1_qnn,
                        s32_qnn,
                        config.fallback_xnnpack && cpu_s1.is_file(),
                    )
                }
                Err(e) => {
                    tracing::warn!(%e, "QNN HTP v81 session init failed, falling back to CPU/XNNPACK");
                    let (name, s1_cpu, s32_cpu) = Self::open_cpu_sessions(
                        api_ptr,
                        env,
                        &cpu_s1,
                        cpu_s32.as_deref(),
                        has_xnnpack,
                        &config,
                        dir,
                    )?;
                    (name, Provider::XnnpackInt8, s1_cpu, s32_cpu, false)
                }
            }
        } else {
            let (name, s1_cpu, s32_cpu) = Self::open_cpu_sessions(
                api_ptr,
                env,
                &cpu_s1,
                cpu_s32.as_deref(),
                has_xnnpack,
                &config,
                dir,
            )?;
            (name, Provider::XnnpackInt8, s1_cpu, s32_cpu, false)
        };

        let mut input_names_c = vec![
            CString::new("input_ids").unwrap(),
            CString::new("position_ids").unwrap(),
            CString::new("attention_mask").unwrap(),
        ];
        let mut output_names_c = vec![CString::new("logits").unwrap()];
        for i in 0..KV_LAYERS {
            input_names_c.push(CString::new(format!("past_key_{i}")).unwrap());
            input_names_c.push(CString::new(format!("past_value_{i}")).unwrap());
            output_names_c.push(CString::new(format!("present_key_{i}")).unwrap());
            output_names_c.push(CString::new(format!("present_value_{i}")).unwrap());
        }
        let input_ptrs = input_names_c.iter().map(|s| s.as_ptr()).collect();
        let output_ptrs = output_names_c.iter().map(|s| s.as_ptr()).collect();

        let kv_cache = vec![vec![0.0f32; KV_TENSOR_LEN]; KV_COUNT];
        let info = BackendInfo {
            name: backend_name,
            max_context_chars: manifest.max_context_chars,
        };
        Ok(Self {
            _library: library,
            api: api_ptr,
            env,
            mem_info,
            s1,
            s32,
            dir: dir.to_path_buf(),
            config,
            tokenizer,
            info,
            provider_used,
            xnnpack_fallback_available,
            providers,
            _input_names_c: input_names_c,
            _output_names_c: output_names_c,
            input_ptrs,
            output_ptrs,
            kv_cache,
            cached_tokens: Vec::with_capacity(P_MAX),
            last_logits: Vec::new(),
        })
    }

    fn open_cpu_sessions(
        api_ptr: *const OrtApi,
        env: OrtEnv,
        cpu_s1: &Path,
        cpu_s32: Option<&Path>,
        has_xnnpack: bool,
        config: &QnnHtpConfig,
        dir: &Path,
    ) -> BoximeResult<(String, OrtSessionHandle, Option<OrtSessionHandle>)> {
        if has_xnnpack
            && let Ok(s1) =
                Self::create_session(api_ptr, env, cpu_s1, Some(Provider::XnnpackInt8), config, dir)
        {
            let s32 = cpu_s32.and_then(|p| {
                Self::create_session(api_ptr, env, p, Some(Provider::XnnpackInt8), config, dir).ok()
            });
            return Ok(("XNNPACK INT8".into(), s1, s32));
        }
        let s1 = Self::create_session(api_ptr, env, cpu_s1, None, config, dir)?;
        let s32 = cpu_s32.and_then(|p| Self::create_session(api_ptr, env, p, None, config, dir).ok());
        Ok(("ORT CPU INT8".into(), s1, s32))
    }

    unsafe fn enumerate_providers(api: &OrtApi) -> BoximeResult<Vec<String>> {
        let mut list = ptr::null_mut();
        let mut count = 0;
        unsafe {
            check_status(
                api,
                (api.get_available_providers)(&mut list, &mut count),
                "GetAvailableProviders",
            )?;
        }
        let mut out = Vec::new();
        if !list.is_null() {
            for i in 0..count {
                let p = unsafe { *list.add(i as usize) };
                if !p.is_null() {
                    out.push(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned());
                }
            }
            let st = unsafe { (api.release_available_providers)(list, count) };
            if !st.is_null() {
                unsafe { (api.release_status)(st) };
            }
        }
        Ok(out)
    }

    fn create_session(
        api_ptr: *const OrtApi,
        env: OrtEnv,
        model_path: &Path,
        provider: Option<Provider>,
        config: &QnnHtpConfig,
        dir: &Path,
    ) -> BoximeResult<OrtSessionHandle> {
        let api = unsafe { &*api_ptr };
        let mut opts: OrtSessionOptions = ptr::null_mut();
        unsafe {
            check_status(
                api,
                (api.create_session_options)(&mut opts),
                "CreateSessionOptions",
            )?;
        }
        let guard_opts = ScopeOpts(opts, api_ptr);
        unsafe {
            check_status(
                api,
                (api.set_graph_opt_level)(opts, ORT_ENABLE_ALL),
                "SetGraphOptLevel",
            )?;
            let threads = if provider == Some(Provider::QnnHtp) { 1 } else { 4 };
            check_status(
                api,
                (api.set_intra_op_num_threads)(opts, threads),
                "SetIntraOpNumThreads",
            )?;
        }

        let mut target_model_path = model_path.to_path_buf();
        if provider == Some(Provider::QnnHtp) {
            // Reuse compiled EP context binary when present to keep cold starts fast.
            let cache_name = format!(
                "ep_ctx_{}",
                model_path
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("s1.onnx")
            );
            let cache_path = dir.join(cache_name);
            let use_cached = cache_path.is_file() && cache_path.metadata().is_ok_and(|m| m.len() > 0);
            if use_cached {
                target_model_path = cache_path;
            } else if config.enable_ep_context {
                let key1 = CString::new("ep.context_enable").unwrap();
                let val1 = CString::new("1").unwrap();
                let key2 = CString::new("ep.context_embed_mode").unwrap();
                let val2 = CString::new("1").unwrap();
                let key3 = CString::new("ep.context_file_path").unwrap();
                let val3 = CString::new(cache_path.to_string_lossy().as_ref()).map_err(err)?;
                unsafe {
                    let _ = (api.add_session_config_entry)(opts, key1.as_ptr(), val1.as_ptr());
                    let _ = (api.add_session_config_entry)(opts, key2.as_ptr(), val2.as_ptr());
                    let _ = (api.add_session_config_entry)(opts, key3.as_ptr(), val3.as_ptr());
                }
            }

            let ep_name = CString::new("QNN").unwrap();
            let arch_num = config.htp_arch.trim_start_matches('v');
            let keys_s = [
                CString::new("backend_path").unwrap(),
                CString::new("htp_arch").unwrap(),
                CString::new("htp_performance_mode").unwrap(),
                CString::new("offload_graph_io_quantization").unwrap(),
            ];
            let vals_s = [
                CString::new(config.backend_path.as_str()).map_err(err)?,
                CString::new(arch_num).map_err(err)?,
                CString::new(config.htp_performance_mode.as_str()).map_err(err)?,
                CString::new("0").unwrap(),
            ];
            let k_ptrs: Vec<*const c_char> = keys_s.iter().map(|s| s.as_ptr()).collect();
            let v_ptrs: Vec<*const c_char> = vals_s.iter().map(|s| s.as_ptr()).collect();
            unsafe {
                check_status(
                    api,
                    (api.append_execution_provider)(
                        opts,
                        ep_name.as_ptr(),
                        k_ptrs.as_ptr(),
                        v_ptrs.as_ptr(),
                        k_ptrs.len(),
                    ),
                    "AppendQNNExecutionProvider",
                )?;
            }
        } else if provider == Some(Provider::XnnpackInt8) {
            let ep_name = CString::new("XNNPACK").unwrap();
            let keys_s = [CString::new("intra_op_num_threads").unwrap()];
            let vals_s = [CString::new("4").unwrap()];
            let k_ptrs = [keys_s[0].as_ptr()];
            let v_ptrs = [vals_s[0].as_ptr()];
            unsafe {
                check_status(
                    api,
                    (api.append_execution_provider)(
                        opts,
                        ep_name.as_ptr(),
                        k_ptrs.as_ptr(),
                        v_ptrs.as_ptr(),
                        1,
                    ),
                    "AppendXNNPACKExecutionProvider",
                )?;
            }
        }

        let model_c = CString::new(target_model_path.to_string_lossy().as_ref()).map_err(err)?;
        let mut session: OrtSession = ptr::null_mut();
        unsafe {
            check_status(
                api,
                (api.create_session)(env, model_c.as_ptr(), opts, &mut session),
                "CreateSession",
            )?;
        }
        drop(guard_opts);
        Ok(OrtSessionHandle {
            ptr: session,
            api: api_ptr,
        })
    }

    fn zero_kv_from(&mut self, keep_slots: usize) {
        let keep = keep_slots.min(P_MAX);
        if keep == 0 {
            for buf in &mut self.kv_cache {
                buf.fill(0.0);
            }
            return;
        }
        if keep >= P_MAX {
            return;
        }
        for buf in &mut self.kv_cache {
            for h in 0..KV_HEADS {
                let start = (h * P_MAX + keep) * HEAD_DIM;
                let end = (h + 1) * P_MAX * HEAD_DIM;
                buf[start..end].fill(0.0);
            }
        }
    }

    fn run_bucket(&mut self, seq: usize, start_pos: usize, tokens: &[i32]) -> BoximeResult<()> {
        debug_assert!(seq == 1 || seq == 32);
        debug_assert!(!tokens.is_empty() && tokens.len() <= seq);
        debug_assert!(start_pos + seq <= P_MAX);

        let session_ptr = if seq == 32 {
            self.s32
                .as_ref()
                .ok_or_else(|| err("s32 session unavailable"))?
                .ptr
        } else {
            self.s1.ptr
        };
        let api = unsafe { &*self.api };

        let mut input_ids = vec![PAD_ID; seq];
        input_ids[..tokens.len()].copy_from_slice(tokens);
        let mut position_ids = Vec::with_capacity(seq);
        let mut attention_mask = vec![0.0f32; seq * P_MAX];
        for r in 0..seq {
            let pos = (start_pos + r) as i32;
            position_ids.push(pos);
            for col in (pos as usize + 1)..P_MAX {
                attention_mask[r * P_MAX + col] = -100.0;
            }
        }

        let ids_shape = [1i64, seq as i64];
        let mask_shape = [1i64, 1i64, seq as i64, P_MAX as i64];
        let kv_shape = [1i64, KV_HEADS as i64, P_MAX as i64, HEAD_DIM as i64];

        let mut in_vals: Vec<OrtValue> = Vec::with_capacity(3 + KV_COUNT);
        let mut out_vals: Vec<OrtValue> = vec![ptr::null_mut(); 1 + KV_COUNT];

        let make_tensor = |data: *mut c_void,
                           bytes: usize,
                           shape: &[i64],
                           ty: c_int|
         -> BoximeResult<OrtValue> {
            let mut v: OrtValue = ptr::null_mut();
            unsafe {
                check_status(
                    api,
                    (api.create_tensor_with_data)(
                        self.mem_info,
                        data,
                        bytes,
                        shape.as_ptr(),
                        shape.len(),
                        ty,
                        &mut v,
                    ),
                    "CreateTensorWithDataAsOrtValue",
                )?;
            }
            Ok(v)
        };

        let run_res = (|| -> BoximeResult<()> {
            in_vals.push(make_tensor(
                input_ids.as_mut_ptr().cast(),
                input_ids.len() * std::mem::size_of::<i32>(),
                &ids_shape,
                ONNX_TENSOR_INT32,
            )?);
            in_vals.push(make_tensor(
                position_ids.as_mut_ptr().cast(),
                position_ids.len() * std::mem::size_of::<i32>(),
                &ids_shape,
                ONNX_TENSOR_INT32,
            )?);
            in_vals.push(make_tensor(
                attention_mask.as_mut_ptr().cast(),
                attention_mask.len() * std::mem::size_of::<f32>(),
                &mask_shape,
                ONNX_TENSOR_FLOAT,
            )?);
            for buf in &mut self.kv_cache {
                in_vals.push(make_tensor(
                    buf.as_mut_ptr().cast(),
                    buf.len() * std::mem::size_of::<f32>(),
                    &kv_shape,
                    ONNX_TENSOR_FLOAT,
                )?);
            }

            unsafe {
                check_status(
                    api,
                    (api.run)(
                        session_ptr,
                        ptr::null_mut(),
                        self.input_ptrs.as_ptr(),
                        in_vals.as_ptr(),
                        in_vals.len(),
                        self.output_ptrs.as_ptr(),
                        out_vals.len(),
                        out_vals.as_mut_ptr(),
                    ),
                    "OrtRun",
                )?;
            }

            // Copy logits for the last real token in this chunk.
            let vocab_size = self.tokenizer.vocab_size();
            let mut logits_raw: *mut c_void = ptr::null_mut();
            unsafe {
                check_status(
                    api,
                    (api.get_tensor_mutable_data)(out_vals[0], &mut logits_raw),
                    "GetTensorMutableData(logits)",
                )?;
            }
            let logits_slice = unsafe {
                std::slice::from_raw_parts(logits_raw.cast::<f32>(), seq * vocab_size)
            };
            let last_offset = (tokens.len() - 1) * vocab_size;
            self.last_logits.clear();
            self.last_logits
                .extend_from_slice(&logits_slice[last_offset..last_offset + vocab_size]);

            // Copy updated present KV caches back into self.kv_cache.
            for i in 0..KV_COUNT {
                let mut kv_raw: *mut c_void = ptr::null_mut();
                unsafe {
                    check_status(
                        api,
                        (api.get_tensor_mutable_data)(out_vals[1 + i], &mut kv_raw),
                        "GetTensorMutableData(kv)",
                    )?;
                }
                let src = unsafe { std::slice::from_raw_parts(kv_raw.cast::<f32>(), KV_TENSOR_LEN) };
                self.kv_cache[i].copy_from_slice(src);
            }
            Ok(())
        })();

        for v in in_vals {
            if !v.is_null() {
                unsafe { (api.release_value)(v) };
            }
        }
        for v in out_vals {
            if !v.is_null() {
                unsafe { (api.release_value)(v) };
            }
        }
        run_res?;

        // Scrub any padded right slots when running an S=32 chunk with fewer than 32 real tokens.
        if tokens.len() < seq {
            self.zero_kv_from(start_pos + tokens.len());
        }
        Ok(())
    }

    fn sync_context(&mut self, context: &str) -> BoximeResult<bool> {
        let mut tokens = self.tokenizer.tokenize(context);
        if tokens.is_empty() {
            self.cached_tokens.clear();
            self.last_logits.clear();
            self.zero_kv_from(0);
            return Ok(false);
        }
        if tokens.len() > P_MAX {
            tokens.drain(..tokens.len() - P_MAX);
        }
        let common = self
            .cached_tokens
            .iter()
            .zip(tokens.iter())
            .take_while(|(a, b)| a == b)
            .count();
        if common == tokens.len() && self.cached_tokens.len() == tokens.len() && !self.last_logits.is_empty() {
            return Ok(true);
        }
        if common < self.cached_tokens.len() {
            self.cached_tokens.truncate(common);
            self.zero_kv_from(common);
        }
        let mut pos = common;
        while pos < tokens.len() {
            let rem = tokens.len() - pos;
            if rem >= 2 && self.s32.is_some() && pos + 32 <= P_MAX {
                let take = rem.min(32);
                self.run_bucket(32, pos, &tokens[pos..pos + take])?;
                self.cached_tokens.extend_from_slice(&tokens[pos..pos + take]);
                pos += take;
            } else {
                self.run_bucket(1, pos, &tokens[pos..pos + 1])?;
                self.cached_tokens.push(tokens[pos]);
                pos += 1;
            }
        }
        Ok(!self.last_logits.is_empty())
    }
}

struct ScopeOpts(OrtSessionOptions, *const OrtApi);
impl Drop for ScopeOpts {
    fn drop(&mut self) {
        if !self.0.is_null() {
            unsafe { ((*self.1).release_session_options)(self.0) };
        }
    }
}

impl AiBackend for BoximeLmBackend {
    fn backend_info(&self) -> BackendInfo {
        self.info.clone()
    }

    fn truncate_kv_cache(&mut self, keep_chars: usize) -> BoximeResult<()> {
        if keep_chars == 0 {
            self.cached_tokens.clear();
            self.last_logits.clear();
            self.zero_kv_from(0);
        }
        Ok(())
    }

    fn rescore_candidates(
        &mut self,
        context: &str,
        candidates: &[String],
    ) -> BoximeResult<Vec<f32>> {
        if candidates.is_empty() {
            return Ok(Vec::new());
        }
        if context.is_empty() || !self.sync_context(context)? {
            return Ok(vec![0.0; candidates.len()]);
        }
        // Compute log-softmax partition function once per rescore batch.
        let max_logit = self
            .last_logits
            .iter()
            .copied()
            .fold(f32::NEG_INFINITY, f32::max);
        let sum_exp: f32 = self
            .last_logits
            .iter()
            .map(|&x| (x - max_logit).exp())
            .sum();
        let lse = max_logit + sum_exp.ln();

        let mut scores = Vec::with_capacity(candidates.len());
        for cand in candidates {
            let token_id = self.tokenizer.lookup_exact(cand).or_else(|| {
                let toks = self.tokenizer.tokenize(cand);
                toks.first().copied().filter(|&id| id > UNK_ID)
            });
            let score = if let Some(id) = token_id {
                let log_p = self.last_logits[id as usize] - lse;
                // Center relative to an average neural log-prob (-8.0) so likely next
                // words receive positive boost without overwhelming strong decoder paths.
                ((log_p + 8.0) * 0.35).clamp(-2.5, 2.5)
            } else {
                0.0
            };
            scores.push(if score.is_finite() { score } else { 0.0 });
        }
        Ok(scores)
    }

    fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>> {
        if limit == 0 || context.is_empty() || !self.sync_context(context)? {
            return Ok(Vec::new());
        }
        let mut best: Vec<(usize, f32)> = Vec::with_capacity(limit + 1);
        for (id, &logit) in self.last_logits.iter().enumerate() {
            if !self.tokenizer.predictable[id] || !logit.is_finite() {
                continue;
            }
            if best.len() < limit || logit > best.last().unwrap().1 {
                let pos = best.partition_point(|&(_, s)| s >= logit);
                best.insert(pos, (id, logit));
                if best.len() > limit {
                    best.pop();
                }
            }
        }
        Ok(best
            .into_iter()
            .map(|(id, _)| self.tokenizer.vocab[id].clone())
            .collect())
    }

    fn activate_fallback(&mut self) -> BoximeResult<bool> {
        if self.provider_used != Provider::QnnHtp || !self.xnnpack_fallback_available {
            return Ok(false);
        }
        let has_xnnpack = self
            .providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("XnnpackExecutionProvider"));
        let cpu_s1 = self.dir.join("cpu_s1.onnx");
        let cpu_s32 = self.dir.join("cpu_s32.onnx");
        let (name, s1, s32) = Self::open_cpu_sessions(
            self.api,
            self.env,
            &cpu_s1,
            cpu_s32.is_file().then_some(cpu_s32.as_path()),
            has_xnnpack,
            &self.config,
            &self.dir,
        )?;
        self.s1 = s1;
        self.s32 = s32;
        self.provider_used = Provider::XnnpackInt8;
        self.xnnpack_fallback_available = false;
        self.info.name = name;
        self.cached_tokens.clear();
        self.last_logits.clear();
        self.zero_kv_from(0);
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_boxime_lm_v81_smoke_if_present() {
        let dir = Path::new("/tmp/boxime-v81-test");
        let ort = Path::new("/usr/lib/libonnxruntime.so");
        if !dir.join("manifest.json").is_file() || !ort.is_file() {
            return;
        }
        let mut backend = BoximeLmBackend::open(dir, Some(ort), QnnHtpConfig::default()).unwrap();
        let info = backend.backend_info();
        assert!(!info.name.is_empty());
        let preds = backend.predict_next_words("今天天气", 6).unwrap();
        assert!(!preds.is_empty(), "expected NWP predictions");
        println!("[{}] '今天天气' -> {:?}", info.name, preds);

        let preds2 = backend.predict_next_words("我想", 6).unwrap();
        assert!(!preds2.is_empty());
        println!("[{}] '我想' -> {:?}", info.name, preds2);

        let scores = backend
            .rescore_candidates("今天天气", &["真好".into(), "不错".into(), "电脑".into()])
            .unwrap();
        assert_eq!(scores.len(), 3);
        assert!(scores.iter().all(|s| s.is_finite()));
        println!("[{}] rescore '今天天气' [真好, 不错, 电脑] -> {:?}", info.name, scores);
    }
}
