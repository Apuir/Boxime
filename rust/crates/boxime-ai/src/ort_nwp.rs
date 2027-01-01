//! Clean-room ONNX Runtime C-API session adapter supporting both:
//! - `boxime-ctx-v2` (`ml-ctx/`): single dynamic-seq INT8 CPU/XNNPACK model (or optional
//!   QNN HTP `s1`/`s16` static buckets) with Prefix KV-Cache + read-only Tree-Mask rescoring.
//! - Legacy v1 (`ml/` `BoximeLM-25M`): static `s1`/`s32` buckets (QNN HTP v81 -> XNNPACK -> CPU).
use crate::{
    AiBackend, BackendInfo, LoadedManifest, Provider, QnnHtpConfig,
    kv_scheduler::{
        KvGeometry, MASK_VALUE, PrefixSyncPlan, VocabTokenizer, build_candidate_tree,
        build_tree_tensors, plan_prefix_sync, score_plan_from_logits, select_next_words,
    },
};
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
    create_session:
        unsafe extern "C" fn(OrtEnv, *const c_char, OrtSessionOptions, *mut OrtSession) -> Status,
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
    _52_to_59: [*const c_void; 8],
    tensor_element_type: unsafe extern "C" fn(*const c_void, *mut c_int) -> Status,
    _61_to_63: [*const c_void; 3],
    tensor_size: unsafe extern "C" fn(*const c_void, *mut usize) -> Status,
    tensor_shape: unsafe extern "C" fn(OrtValue, *mut *mut c_void) -> Status,
    _66_to_68: [*const c_void; 3],
    create_cpu_memory_info: unsafe extern "C" fn(c_int, c_int, *mut OrtMemoryInfo) -> Status,
    _70_to_91: [*const c_void; 22],
    release_env: unsafe extern "C" fn(OrtEnv),
    release_status: unsafe extern "C" fn(Status),
    release_memory_info: unsafe extern "C" fn(OrtMemoryInfo),
    release_session: unsafe extern "C" fn(OrtSession),
    release_value: unsafe extern "C" fn(OrtValue),
    _97_to_98: [*const c_void; 2],
    release_shape: unsafe extern "C" fn(*mut c_void),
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
        unsafe { CStr::from_ptr(msg) }
            .to_string_lossy()
            .into_owned()
    };
    unsafe { (api.release_status)(status) };
    Err(err(format!("{context}: {text}")))
}

// The graph and its manifest are independent files. Never infer the size of a
// native allocation from tokenizer or KV metadata alone.
unsafe fn checked_floats<'a>(
    api: &OrtApi,
    value: &'a OrtValue,
    expected: usize,
) -> BoximeResult<&'a [f32]> {
    if value.is_null() || expected == 0 {
        return Err(err("missing output tensor"));
    }
    unsafe {
        let mut info = ptr::null_mut();
        check_status(
            api,
            (api.tensor_shape)(*value, &mut info),
            "GetTensorTypeAndShape",
        )?;
        if info.is_null() {
            return Err(err("missing output shape"));
        }
        let mut size = 0;
        let mut dtype = 0;
        let result = check_status(
            api,
            (api.tensor_element_type)(info, &mut dtype),
            "GetTensorElementType",
        )
        .and_then(|_| {
            check_status(
                api,
                (api.tensor_size)(info, &mut size),
                "GetTensorShapeElementCount",
            )
        });
        (api.release_shape)(info);
        result?;
        if dtype != ONNX_TENSOR_FLOAT || size != expected {
            return Err(err("output tensor type or length disagrees with manifest"));
        }
        let mut raw = ptr::null_mut();
        check_status(
            api,
            (api.get_tensor_mutable_data)(*value, &mut raw),
            "GetTensorMutableData",
        )?;
        if raw.is_null() || !raw.cast::<f32>().is_aligned() {
            return Err(err("invalid tensor storage"));
        }
        Ok(std::slice::from_raw_parts(raw.cast::<f32>(), expected))
    }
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

enum SessionLayout {
    /// Single ONNX session accepting arbitrary sequence length `1..=kv_max_len`.
    Dynamic(OrtSessionHandle),
    /// Static bucketed sessions (e.g. `s1` + optional `s16` or `s32` for QNN HTP / legacy v1).
    Buckets {
        s1: OrtSessionHandle,
        batch: Option<(usize, OrtSessionHandle)>,
    },
}

struct CpuFallbackSpec {
    primary: PathBuf,
    batch: Option<(usize, PathBuf)>,
    dynamic_seq: bool,
}

struct OrtRuntime {
    _library: Library,
    api: *const OrtApi,
    env: OrtEnv,
    mem_info: OrtMemoryInfo,
}

pub struct BoximeLmBackend {
    // Session destructors use the runtime vtable. Rust drops fields in declaration order.
    sessions: SessionLayout,
    runtime: OrtRuntime,
    dir: PathBuf,
    config: QnnHtpConfig,
    geom: KvGeometry,
    tokenizer: VocabTokenizer,
    info: BackendInfo,
    provider_used: Provider,
    cpu_fallback: Option<CpuFallbackSpec>,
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

impl Drop for OrtRuntime {
    fn drop(&mut self) {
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

type CheckedPackage = (
    LoadedManifest,
    VocabTokenizer,
    Option<HashMap<String, BucketEntry>>,
);

impl BoximeLmBackend {
    pub fn validate_files(dir: &Path, config: &QnnHtpConfig) -> BoximeResult<()> {
        Self::checked_package(dir, config).map(|_| ())
    }

    fn checked_package(dir: &Path, config: &QnnHtpConfig) -> BoximeResult<CheckedPackage> {
        let loaded = LoadedManifest::load(dir, config)?;
        let (tokenizer, buckets) = match &loaded {
            LoadedManifest::V2(m) => {
                let t = &m.tokenizer;
                let first = t.eos_id.max(t.bos_id).max(t.unk_id).max(t.pad_id) + 1;
                let tok = VocabTokenizer::load_with_specials(
                    &dir.join(&t.file),
                    t.pad_id,
                    t.unk_id,
                    first,
                )?;
                if tok.vocab_size() != m.architecture.vocab_size {
                    return Err(err("tokenizer size mismatch"));
                }
                (tok, None)
            }
            LoadedManifest::V1(_) => {
                let tok = VocabTokenizer::load(&dir.join("vocab.json"))?;
                if tok.vocab_size() > 262144 {
                    return Err(err("oversized tokenizer"));
                }
                let path = dir.join("buckets.json");
                let buckets: Option<HashMap<String, BucketEntry>> = if path.is_file() {
                    Some(serde_json::from_reader(File::open(path)?).map_err(err)?)
                } else {
                    None
                };
                if let Some(bucket) = buckets.as_ref().and_then(|b| b.get("32")) {
                    bucket.qnn.verify(dir, &["W8A16", "W8A8"])?;
                    bucket.xnnpack.verify(dir, &["INT8"])?;
                }
                (tok, buckets)
            }
        };
        Ok((loaded, tokenizer, buckets))
    }

    /// Load and verify either a `boxime-ctx-v2` (`ml-ctx/`) or legacy v1 (`ml/`) model directory.
    /// Automatically selects `QNNExecutionProvider` (when QNN artifacts exist) ->
    /// `XnnpackExecutionProvider` -> `CPUExecutionProvider`.
    pub fn open(
        dir: &Path,
        ort_library: Option<&Path>,
        config: QnnHtpConfig,
    ) -> BoximeResult<Self> {
        let (loaded, tokenizer, buckets) = Self::checked_package(dir, &config)?;
        let (geom, max_context_chars, qnn_spec, cpu_spec) = match &loaded {
            LoadedManifest::V2(m) => {
                let a = &m.architecture;
                let geom = KvGeometry {
                    layers: a.layers,
                    kv_heads: a.kv_heads,
                    head_dim: a.head_dim,
                    kv_max_len: a.kv_max_len,
                    prefix_max_len: a.prefix_max_len,
                    tree_max_nodes: a.tree_max_nodes,
                    default_context_tokens: a.default_context_tokens,
                    has_cache_positions: a.has_cache_positions,
                };
                let qnn = m.qnn.as_ref().map(|q| {
                    let s1 = (dir.join(&q.s1.file), q.s1.sha256.clone());
                    let batch = q
                        .s16
                        .as_ref()
                        .map(|b| (16usize, dir.join(&b.file), b.sha256.clone()))
                        .filter(|(_, p, _)| p.is_file());
                    (s1, batch)
                });
                let cpu = CpuFallbackSpec {
                    primary: dir.join(&m.cpu.file),
                    batch: None,
                    dynamic_seq: m.cpu.dynamic_seq,
                };
                (geom, m.max_context_chars, qnn, cpu)
            }
            LoadedManifest::V1(m) => {
                let qnn_s1 = (dir.join(&m.qnn.file), m.qnn.sha256.clone());
                let qnn_s32 = buckets
                    .as_ref()
                    .and_then(|b| b.get("32"))
                    .map(|e| (32usize, dir.join(&e.qnn.file), e.qnn.sha256.clone()))
                    .filter(|(_, p, _)| p.is_file());
                let cpu_s1 = m
                    .xnnpack
                    .as_ref()
                    .map(|f| dir.join(&f.file))
                    .unwrap_or_else(|| dir.join("cpu_s1.onnx"));
                let cpu_s32 = buckets
                    .as_ref()
                    .and_then(|b| b.get("32"))
                    .map(|e| (32usize, dir.join(&e.xnnpack.file)))
                    .filter(|(_, p)| p.is_file());
                let cpu = CpuFallbackSpec {
                    primary: cpu_s1,
                    batch: cpu_s32,
                    dynamic_seq: false,
                };
                (
                    KvGeometry::legacy_v1(),
                    m.max_context_chars,
                    Some((qnn_s1, qnn_s32)),
                    cpu,
                )
            }
        };

        let lib_path = ort_library.unwrap_or_else(|| Path::new("libonnxruntime.so"));
        let library = unsafe { Library::new(lib_path) }.map_err(err)?;
        let api_ptr: *const OrtApi = unsafe {
            let get_base = library
                .get::<unsafe extern "C" fn() -> *const OrtApiBase>(b"OrtGetApiBase\0")
                .map_err(err)?;
            let base = get_base().as_ref().ok_or_else(|| err("null OrtApiBase"))?;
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

        let runtime = OrtRuntime {
            _library: library,
            api: api_ptr,
            env,
            mem_info,
        };
        let has_qnn = providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("QNNExecutionProvider"));
        let has_xnnpack = providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("XnnpackExecutionProvider"));

        let (backend_name, provider_used, sessions, cpu_fallback) = if has_qnn
            && let Some(((qnn_s1_path, qnn_s1_sha), qnn_batch)) = qnn_spec
        {
            match Self::create_session(
                api_ptr,
                env,
                &qnn_s1_path,
                Some(&qnn_s1_sha),
                Some(Provider::QnnHtp),
                &config,
                dir,
            ) {
                Ok(s1_qnn) => {
                    let batch_qnn = qnn_batch.and_then(|(b_seq, path, sha)| {
                        Self::create_session(
                            api_ptr,
                            env,
                            &path,
                            Some(&sha),
                            Some(Provider::QnnHtp),
                            &config,
                            dir,
                        )
                        .ok()
                        .map(|sess| (b_seq, sess))
                    });
                    let fb =
                        (config.fallback_xnnpack && cpu_spec.primary.is_file()).then_some(cpu_spec);
                    (
                        format!("QNN HTP {}", config.htp_arch),
                        Provider::QnnHtp,
                        SessionLayout::Buckets {
                            s1: s1_qnn,
                            batch: batch_qnn,
                        },
                        fb,
                    )
                }
                Err(e) => {
                    tracing::warn!(%e, "QNN HTP session init failed, falling back to CPU/XNNPACK");
                    let (name, layout) = Self::open_cpu_sessions(
                        api_ptr,
                        env,
                        &cpu_spec,
                        has_xnnpack,
                        &config,
                        dir,
                    )?;
                    (name, Provider::XnnpackInt8, layout, None)
                }
            }
        } else {
            let (name, layout) =
                Self::open_cpu_sessions(api_ptr, env, &cpu_spec, has_xnnpack, &config, dir)?;
            (name, Provider::XnnpackInt8, layout, None)
        };

        let mut input_names_c = vec![
            CString::new("input_ids").unwrap(),
            CString::new("position_ids").unwrap(),
        ];
        if geom.has_cache_positions {
            input_names_c.push(CString::new("cache_positions").unwrap());
        }
        input_names_c.push(CString::new("attention_mask").unwrap());

        let mut output_names_c = vec![CString::new("logits").unwrap()];
        for i in 0..geom.layers {
            input_names_c.push(CString::new(format!("past_key_{i}")).unwrap());
            input_names_c.push(CString::new(format!("past_value_{i}")).unwrap());
            output_names_c.push(CString::new(format!("present_key_{i}")).unwrap());
            output_names_c.push(CString::new(format!("present_value_{i}")).unwrap());
        }
        let input_ptrs = input_names_c.iter().map(|s| s.as_ptr()).collect();
        let output_ptrs = output_names_c.iter().map(|s| s.as_ptr()).collect();

        let kv_cache = vec![vec![0.0f32; geom.kv_tensor_len()]; geom.kv_tensor_count()];
        let info = BackendInfo {
            name: backend_name,
            max_context_chars,
        };
        Ok(Self {
            runtime,
            sessions,
            dir: dir.to_path_buf(),
            config,
            geom,
            tokenizer,
            info,
            provider_used,
            cpu_fallback,
            providers,
            _input_names_c: input_names_c,
            _output_names_c: output_names_c,
            input_ptrs,
            output_ptrs,
            kv_cache,
            cached_tokens: Vec::with_capacity(geom.prefix_max_len),
            last_logits: Vec::new(),
        })
    }

    fn open_cpu_sessions(
        api_ptr: *const OrtApi,
        env: OrtEnv,
        spec: &CpuFallbackSpec,
        has_xnnpack: bool,
        config: &QnnHtpConfig,
        dir: &Path,
    ) -> BoximeResult<(String, SessionLayout)> {
        if has_xnnpack
            && let Ok(primary) = Self::create_session(
                api_ptr,
                env,
                &spec.primary,
                None,
                Some(Provider::XnnpackInt8),
                config,
                dir,
            )
        {
            if spec.dynamic_seq {
                return Ok(("XNNPACK INT8".into(), SessionLayout::Dynamic(primary)));
            }
            let batch = spec.batch.as_ref().and_then(|(b_seq, path)| {
                Self::create_session(
                    api_ptr,
                    env,
                    path,
                    None,
                    Some(Provider::XnnpackInt8),
                    config,
                    dir,
                )
                .ok()
                .map(|sess| (*b_seq, sess))
            });
            return Ok((
                "XNNPACK INT8".into(),
                SessionLayout::Buckets { s1: primary, batch },
            ));
        }

        let primary = Self::create_session(api_ptr, env, &spec.primary, None, None, config, dir)?;
        if spec.dynamic_seq {
            return Ok(("ORT CPU INT8".into(), SessionLayout::Dynamic(primary)));
        }
        let batch = spec.batch.as_ref().and_then(|(b_seq, path)| {
            Self::create_session(api_ptr, env, path, None, None, config, dir)
                .ok()
                .map(|sess| (*b_seq, sess))
        });
        Ok((
            "ORT CPU INT8".into(),
            SessionLayout::Buckets { s1: primary, batch },
        ))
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
        model_sha256: Option<&str>,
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
            let threads = if provider == Some(Provider::QnnHtp) {
                1
            } else {
                4
            };
            check_status(
                api,
                (api.set_intra_op_num_threads)(opts, threads),
                "SetIntraOpNumThreads",
            )?;
        }

        let mut target_model_path = model_path.to_path_buf();
        if provider == Some(Provider::QnnHtp) {
            // Tie cached EPContext filenames to the source ONNX digest so updated models
            // never silently load stale compiled Hexagon graphs.
            let hash_tag = model_sha256
                .map(|s| &s[..s.len().min(8)])
                .filter(|s| !s.is_empty());
            let base_name = model_path
                .file_name()
                .and_then(|s| s.to_str())
                .unwrap_or("s1.onnx");
            let cache_name = match hash_tag {
                Some(tag) => format!("ep_ctx_{tag}_{base_name}"),
                None => format!("ep_ctx_{base_name}"),
            };
            let cache_path = dir.join(cache_name);
            let use_cached =
                cache_path.is_file() && cache_path.metadata().is_ok_and(|m| m.len() > 0);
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
        let p_max = self.geom.kv_max_len;
        let keep = keep_slots.min(p_max);
        if keep == 0 {
            for buf in &mut self.kv_cache {
                buf.fill(0.0);
            }
            return;
        }
        if keep >= p_max {
            return;
        }
        for buf in &mut self.kv_cache {
            for h in 0..self.geom.kv_heads {
                let start = (h * p_max + keep) * self.geom.head_dim;
                let end = (h + 1) * p_max * self.geom.head_dim;
                buf[start..end].fill(0.0);
            }
        }
    }

    fn select_session_ptr(&self, seq: usize) -> BoximeResult<OrtSession> {
        match &self.sessions {
            SessionLayout::Dynamic(s) => Ok(s.ptr),
            SessionLayout::Buckets { s1, batch } => {
                if seq == 1 {
                    Ok(s1.ptr)
                } else if let Some((b_seq, handle)) = batch
                    && *b_seq == seq
                {
                    Ok(handle.ptr)
                } else {
                    Err(err(format!("no static bucket session for seq={seq}")))
                }
            }
        }
    }

    /// Executes one ORT forward step. When `commit_kv == false` (Tree-Mask rescoring),
    /// `self.kv_cache` and `self.last_logits` are left completely untouched and the full
    /// `[seq * vocab_size]` logits buffer is returned.
    #[allow(clippy::too_many_arguments)]
    fn run_step(
        &mut self,
        mut input_ids: Vec<i32>,
        mut position_ids: Vec<i32>,
        mut cache_positions: Vec<i32>,
        mut attention_mask: Vec<f32>,
        seq: usize,
        valid_len: usize,
        commit_kv: bool,
    ) -> BoximeResult<Option<Vec<f32>>> {
        let session_ptr = self.select_session_ptr(seq)?;
        let api = unsafe { &*self.runtime.api };
        let p_max = self.geom.kv_max_len;
        let kv_count = self.geom.kv_tensor_count();
        let kv_len = self.geom.kv_tensor_len();

        let ids_shape = [1i64, seq as i64];
        let mask_shape = [1i64, 1i64, seq as i64, p_max as i64];
        let kv_shape = [
            1i64,
            self.geom.kv_heads as i64,
            p_max as i64,
            self.geom.head_dim as i64,
        ];

        let mut in_vals: Vec<OrtValue> = Vec::with_capacity(self.input_ptrs.len());
        let mut out_vals: Vec<OrtValue> = vec![ptr::null_mut(); self.output_ptrs.len()];

        let make_tensor =
            |data: *mut c_void, bytes: usize, shape: &[i64], ty: c_int| -> BoximeResult<OrtValue> {
                let mut v: OrtValue = ptr::null_mut();
                unsafe {
                    check_status(
                        api,
                        (api.create_tensor_with_data)(
                            self.runtime.mem_info,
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

        let run_res = (|| -> BoximeResult<Option<Vec<f32>>> {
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
            if self.geom.has_cache_positions {
                in_vals.push(make_tensor(
                    cache_positions.as_mut_ptr().cast(),
                    cache_positions.len() * std::mem::size_of::<i32>(),
                    &ids_shape,
                    ONNX_TENSOR_INT32,
                )?);
            }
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

            let vocab_size = self.tokenizer.vocab_size();
            let logits_slice = unsafe { checked_floats(api, &out_vals[0], seq * vocab_size)? };
            if commit_kv {
                let last_offset = (valid_len - 1) * vocab_size;
                self.last_logits.clear();
                self.last_logits
                    .extend_from_slice(&logits_slice[last_offset..last_offset + vocab_size]);

                for i in 0..kv_count {
                    let src = unsafe { checked_floats(api, &out_vals[1 + i], kv_len)? };
                    self.kv_cache[i].copy_from_slice(src);
                }
                Ok(None)
            } else {
                Ok(Some(logits_slice[..valid_len * vocab_size].to_vec()))
            }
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
        run_res
    }

    fn run_sequential_chunk(
        &mut self,
        seq: usize,
        start_pos: usize,
        tokens: &[i32],
    ) -> BoximeResult<()> {
        let p_max = self.geom.kv_max_len;
        let mut input_ids = vec![self.tokenizer.pad_id; seq];
        input_ids[..tokens.len()].copy_from_slice(tokens);
        let mut position_ids = Vec::with_capacity(seq);
        let mut attention_mask = vec![0.0f32; seq * p_max];
        for r in 0..seq {
            let pos = (start_pos + r) as i32;
            position_ids.push(pos);
            for col in (pos as usize + 1)..p_max {
                attention_mask[r * p_max + col] = MASK_VALUE;
            }
        }
        let cache_positions = position_ids.clone();
        self.run_step(
            input_ids,
            position_ids,
            cache_positions,
            attention_mask,
            seq,
            tokens.len(),
            true,
        )?;
        if tokens.len() < seq {
            self.zero_kv_from(start_pos + tokens.len());
        }
        Ok(())
    }

    fn sync_context(&mut self, context: &str) -> BoximeResult<bool> {
        let tokens = self.tokenizer.tokenize(context);
        match plan_prefix_sync(
            &self.cached_tokens,
            !self.last_logits.is_empty(),
            &tokens,
            self.geom,
        ) {
            PrefixSyncPlan::Empty => {
                self.cached_tokens.clear();
                self.last_logits.clear();
                self.zero_kv_from(0);
                Ok(false)
            }
            PrefixSyncPlan::CacheHit => Ok(true),
            PrefixSyncPlan::Advance {
                keep_slots,
                append_tokens,
            } => {
                if keep_slots < self.cached_tokens.len() {
                    self.cached_tokens.truncate(keep_slots);
                    self.zero_kv_from(keep_slots);
                }
                let mut pos = keep_slots;
                let dynamic = matches!(self.sessions, SessionLayout::Dynamic(_));
                if dynamic {
                    if !append_tokens.is_empty() {
                        self.run_sequential_chunk(append_tokens.len(), pos, &append_tokens)?;
                        self.cached_tokens.extend_from_slice(&append_tokens);
                    }
                } else {
                    let batch_seq = match &self.sessions {
                        SessionLayout::Buckets {
                            batch: Some((b_seq, _)),
                            ..
                        } => Some(*b_seq),
                        _ => None,
                    };
                    let mut idx = 0;
                    while idx < append_tokens.len() {
                        let rem = append_tokens.len() - idx;
                        if let Some(b_seq) = batch_seq
                            && rem >= 2
                            && pos + b_seq <= self.geom.kv_max_len
                        {
                            let take = rem.min(b_seq);
                            self.run_sequential_chunk(b_seq, pos, &append_tokens[idx..idx + take])?;
                            self.cached_tokens
                                .extend_from_slice(&append_tokens[idx..idx + take]);
                            pos += take;
                            idx += take;
                        } else {
                            self.run_sequential_chunk(1, pos, &append_tokens[idx..idx + 1])?;
                            self.cached_tokens.push(append_tokens[idx]);
                            pos += 1;
                            idx += 1;
                        }
                    }
                }
                Ok(!self.last_logits.is_empty())
            }
        }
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

    fn warmup_context(&mut self, context: &str) -> BoximeResult<()> {
        if !context.is_empty() {
            let _ = self.sync_context(context)?;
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

        let prefix_len = self.cached_tokens.len();
        let avail_tree = if self.geom.has_cache_positions {
            self.geom
                .tree_max_nodes
                .min(self.geom.kv_max_len.saturating_sub(prefix_len))
        } else {
            0
        };
        let plan = build_candidate_tree(&self.tokenizer, candidates, avail_tree);

        if plan.nodes.is_empty() {
            return Ok(score_plan_from_logits(&plan, &self.last_logits, None));
        }

        // Determine execution sequence length for the read-only Tree-Mask forward pass.
        let target_seq = match &self.sessions {
            SessionLayout::Dynamic(_) => Some(plan.nodes.len()),
            SessionLayout::Buckets { batch, .. } => {
                if plan.nodes.len() == 1 && prefix_len < self.geom.kv_max_len {
                    Some(1)
                } else if let Some((b_seq, _)) = batch
                    && plan.nodes.len() <= *b_seq
                    && prefix_len + *b_seq <= self.geom.kv_max_len
                {
                    Some(*b_seq)
                } else {
                    None
                }
            }
        };

        let tree_logits = if let Some(seq_len) = target_seq {
            let tensors = build_tree_tensors(
                &plan,
                prefix_len,
                seq_len,
                self.geom.kv_max_len,
                self.tokenizer.pad_id,
            )?;
            // Read-only pass (`commit_kv = false`) keeps the live Prefix KV-Cache pristine.
            self.run_step(
                tensors.input_ids,
                tensors.position_ids,
                tensors.cache_positions,
                tensors.attention_mask,
                tensors.seq_len,
                plan.nodes.len(),
                false,
            )?
        } else {
            None
        };

        let vocab_size = self.tokenizer.vocab_size();
        let tree_ref = tree_logits.as_deref().map(|buf| (buf, vocab_size));
        Ok(score_plan_from_logits(&plan, &self.last_logits, tree_ref))
    }

    fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>> {
        if limit == 0 || context.is_empty() || !self.sync_context(context)? {
            return Ok(Vec::new());
        }
        Ok(select_next_words(
            &self.tokenizer,
            &self.last_logits,
            self.cached_tokens.last().copied(),
            limit,
            0.005,
        ))
    }

    fn activate_fallback(&mut self) -> BoximeResult<bool> {
        if self.provider_used != Provider::QnnHtp {
            return Ok(false);
        }
        let Some(spec) = self.cpu_fallback.take() else {
            return Ok(false);
        };
        let has_xnnpack = self
            .providers
            .iter()
            .any(|p| p.eq_ignore_ascii_case("XnnpackExecutionProvider"));
        let (name, layout) = Self::open_cpu_sessions(
            self.runtime.api,
            self.runtime.env,
            &spec,
            has_xnnpack,
            &self.config,
            &self.dir,
        )?;
        self.sessions = layout;
        self.provider_used = Provider::XnnpackInt8;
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
    fn ort_tensor_bounds() {
        let Some(root) = std::env::var_os("BOXIME_TEST_GRAPH") else {
            return;
        };
        for name in ["good", "short"] {
            let mut backend =
                BoximeLmBackend::open(&Path::new(&root).join(name), None, QnnHtpConfig::default())
                    .unwrap();
            let prediction = backend.predict_next_words("日月", 2);
            if name == "good" {
                assert!(!prediction.unwrap().is_empty());
                assert_eq!(
                    backend
                        .rescore_candidates("日月", &["星云".into(), "星月".into()])
                        .unwrap()
                        .len(),
                    2
                );
            } else {
                assert!(
                    prediction
                        .unwrap_err()
                        .to_string()
                        .contains("tensor type or length")
                );
            }
        }
    }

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
        let scores = backend
            .rescore_candidates("今天天气", &["真好".into(), "不错".into(), "电脑".into()])
            .unwrap();
        assert_eq!(scores.len(), 3);
        assert!(scores.iter().all(|s| s.is_finite()));
    }

    #[test]
    fn live_boxime_ctx_smoke_if_present() {
        let dir = Path::new("/tmp/boxime-ctx-smoke");
        let ort = Path::new("/usr/lib/libonnxruntime.so");
        if !dir.join("manifest.json").is_file() || !ort.is_file() {
            return;
        }
        let t0 = std::time::Instant::now();
        let mut backend = BoximeLmBackend::open(dir, Some(ort), QnnHtpConfig::default()).unwrap();
        let load_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let info = backend.backend_info();
        println!(
            "Loaded {} ({}) in {:.1} ms",
            info.name,
            dir.display(),
            load_ms
        );

        for ctx in [
            "今天下午我们去食堂",
            "代码写完记得跑一下",
            "今晚要不要一起开黑打",
            "今天天气",
            "最近大模型推理量化进展",
        ] {
            backend.truncate_kv_cache(0).unwrap();
            let t1 = std::time::Instant::now();
            let preds = backend.predict_next_words(ctx, 8).unwrap();
            let prefill_ms = t1.elapsed().as_secs_f64() * 1000.0;
            // Second call on same context MUST hit KV cache in < 1 ms.
            let t2 = std::time::Instant::now();
            let preds_cached = backend.predict_next_words(ctx, 8).unwrap();
            let cached_ms = t2.elapsed().as_secs_f64() * 1000.0;
            assert_eq!(preds, preds_cached);
            assert!(!preds.is_empty());
            println!("NWP '{ctx}' (prefill={prefill_ms:.2}ms, hit={cached_ms:.3}ms) -> {preds:?}");
        }

        // Verify incremental +1 token append & Tree-Mask multi-token candidate rescoring.
        backend.truncate_kv_cache(0).unwrap();
        backend.warmup_context("写完代码记得跑").unwrap();
        let t_inc = std::time::Instant::now();
        backend.warmup_context("写完代码记得跑单元").unwrap();
        let inc_ms = t_inc.elapsed().as_secs_f64() * 1000.0;

        let t_single = std::time::Instant::now();
        let s_single = backend
            .rescore_candidates(
                "写完代码记得跑单元",
                &["测试".into(), "厕所".into(), "策略".into()],
            )
            .unwrap();
        let single_ms = t_single.elapsed().as_secs_f64() * 1000.0;
        println!(
            "Rescore single-tok (inc_warmup={inc_ms:.2}ms, score={single_ms:.3}ms) [测试, 厕所, 策略] -> {s_single:?}"
        );
        assert!(s_single[0] > s_single[1]);

        let t_tree = std::time::Instant::now();
        let s_tree = backend
            .rescore_candidates(
                "最近在研究端侧",
                &[
                    "人工智能".into(),
                    "人工服务".into(),
                    "模型量化".into(),
                    "红烧肉".into(),
                ],
            )
            .unwrap();
        let tree_ms = t_tree.elapsed().as_secs_f64() * 1000.0;
        println!(
            "Rescore multi-tok Tree-Mask (total={tree_ms:.2}ms) [人工智能, 人工服务, 模型量化, 红烧肉] -> {s_tree:?}"
        );
        assert!(s_tree[0] > s_tree[3]);
    }
}
