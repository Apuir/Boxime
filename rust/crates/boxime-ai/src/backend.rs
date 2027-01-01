use boxime_core::{BoximeError, BoximeResult};
use libloading::Library;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    ffi::{CStr, c_char, c_int, c_void},
    fs::File,
    io,
    path::{Path, PathBuf},
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BackendInfo {
    pub name: String,
    pub max_context_chars: usize,
}

pub trait AiBackend: Send + 'static {
    /// Return one score per candidate, in input order.
    fn rescore_candidates(
        &mut self,
        context: &str,
        candidates: &[String],
    ) -> BoximeResult<Vec<f32>>;
    fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>>;
    fn backend_info(&self) -> BackendInfo;
    /// Only the common prefix with the next prompt may be reused.
    fn truncate_kv_cache(&mut self, keep_chars: usize) -> BoximeResult<()>;
    /// Synchronize the Prefix KV-Cache without emitting candidate scores or predictions.
    fn warmup_context(&mut self, context: &str) -> BoximeResult<()> {
        let _ = context;
        Ok(())
    }
    fn activate_fallback(&mut self) -> BoximeResult<bool> {
        Ok(false)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QnnHtpConfig {
    pub htp_arch: String,
    pub backend_path: String,
    pub htp_performance_mode: String,
    pub enable_ep_context: bool,
    pub static_seq_buckets: Vec<usize>,
    pub kv_max_len: usize,
    pub fallback_xnnpack: bool,
}
impl Default for QnnHtpConfig {
    fn default() -> Self {
        Self {
            htp_arch: "v81".into(),
            backend_path: "libQnnHtp.so".into(),
            htp_performance_mode: "burst".into(),
            enable_ep_context: true,
            static_seq_buckets: vec![1, 32],
            kv_max_len: 128,
            fallback_xnnpack: true,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelFile {
    pub file: String,
    pub sha256: String,
    pub quantization: String,
}

/// `manifest.json` in the model directory. File names are relative to that
/// directory and digests are hexadecimal SHA-256 of the entire ONNX file.
///
/// ```json
/// {
///   "model_name": "boxime", "model_version": "1",
///   "max_context_chars": 128, "static_seq_buckets": [1, 32], "kv_max_len": 128,
///   "qnn": {"file": "htp.onnx", "sha256": "...", "quantization": "W8A16"},
///   "xnnpack": {"file": "cpu.onnx", "sha256": "...", "quantization": "INT8"}
/// }
/// ```
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelManifest {
    pub model_name: String,
    pub model_version: String,
    pub max_context_chars: usize,
    pub static_seq_buckets: Vec<usize>,
    pub kv_max_len: usize,
    pub qnn: ModelFile,
    pub xnnpack: Option<ModelFile>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CtxArchitecture {
    pub vocab_size: usize,
    pub embed_dim: usize,
    pub dim: usize,
    pub layers: usize,
    pub heads: usize,
    pub kv_heads: usize,
    pub head_dim: usize,
    pub kv_max_len: usize,
    pub prefix_max_len: usize,
    pub tree_max_nodes: usize,
    #[serde(default = "default_ctx_tokens")]
    pub default_context_tokens: usize,
    #[serde(default = "default_true_bool")]
    pub has_cache_positions: bool,
}

fn default_ctx_tokens() -> usize {
    8
}

fn default_true_bool() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CtxTokenizerMeta {
    pub file: String,
    #[serde(default)]
    pub pad_id: i32,
    #[serde(default = "default_unk_id")]
    pub unk_id: i32,
    #[serde(default = "default_bos_id")]
    pub bos_id: i32,
    #[serde(default = "default_eos_id")]
    pub eos_id: i32,
}

fn default_unk_id() -> i32 {
    1
}
fn default_bos_id() -> i32 {
    2
}
fn default_eos_id() -> i32 {
    3
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CtxCpuFile {
    pub file: String,
    pub sha256: String,
    pub quantization: String,
    #[serde(default = "default_true_bool")]
    pub dynamic_seq: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CtxQnnFiles {
    pub s1: ModelFile,
    pub s16: Option<ModelFile>,
}

/// Self-describing `boxime-ctx-v2` manifest exported by `ml-ctx/`.
/// Supports universal single-file dynamic INT8/FP32 CPU graphs and optional QNN HTP buckets.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CtxManifest {
    pub format: String,
    pub model_name: String,
    pub model_version: String,
    pub max_context_chars: usize,
    pub architecture: CtxArchitecture,
    pub tokenizer: CtxTokenizerMeta,
    pub cpu: CtxCpuFile,
    pub qnn: Option<CtxQnnFiles>,
}

#[derive(Debug, Clone)]
pub enum LoadedManifest {
    V1(Box<ModelManifest>),
    V2(Box<CtxManifest>),
}

impl LoadedManifest {
    pub fn load(dir: &Path, config: &QnnHtpConfig) -> BoximeResult<Self> {
        let value: serde_json::Value =
            serde_json::from_reader(File::open(dir.join("manifest.json"))?).map_err(error)?;
        if value.get("format").and_then(|v| v.as_str()) == Some("boxime-ctx-v2") {
            let manifest: CtxManifest = serde_json::from_value(value).map_err(error)?;
            manifest.verify(dir)?;
            Ok(Self::V2(Box::new(manifest)))
        } else {
            Ok(Self::V1(Box::new(ModelManifest::load(dir, config)?)))
        }
    }
}

impl CtxManifest {
    pub fn verify(&self, dir: &Path) -> BoximeResult<()> {
        let a = &self.architecture;
        if self.format != "boxime-ctx-v2"
            || self.model_name.trim().is_empty()
            || self.model_version.trim().is_empty()
            || self.max_context_chars == 0
            || a.layers == 0
            || a.kv_heads == 0
            || a.head_dim == 0
            || a.kv_max_len == 0
            || a.kv_max_len > 512
            || a.prefix_max_len == 0
            || a.prefix_max_len.saturating_add(a.tree_max_nodes) > a.kv_max_len
            || !(1..=a.prefix_max_len).contains(&a.default_context_tokens)
            || a.layers > 64
            || a.kv_heads > 64
            || a.head_dim > 512
            || a.layers * a.kv_heads * a.head_dim * a.kv_max_len > 8 * 1024 * 1024
            || !(5..=262144).contains(&a.vocab_size)
            || self.max_context_chars > 4096
            || [
                self.tokenizer.pad_id,
                self.tokenizer.unk_id,
                self.tokenizer.bos_id,
                self.tokenizer.eos_id,
            ]
            .iter()
            .any(|&v| v < 0 || v as usize >= a.vocab_size)
        {
            return Err(error("invalid boxime-ctx-v2 manifest architecture"));
        }
        let cpu_file = ModelFile {
            file: self.cpu.file.clone(),
            sha256: self.cpu.sha256.clone(),
            quantization: self.cpu.quantization.clone(),
        };
        cpu_file.verify(dir, &["INT8", "FP32"])?;
        let tok_path = Path::new(&self.tokenizer.file);
        if tok_path.file_name() != Some(tok_path.as_os_str()) || !dir.join(tok_path).is_file() {
            return Err(error("missing or invalid tokenizer file in manifest"));
        }
        if let Some(qnn) = &self.qnn {
            qnn.s1.verify(dir, &["W8A16", "W8A8"])?;
            if let Some(s16) = &qnn.s16 {
                s16.verify(dir, &["W8A16", "W8A8"])?;
            }
        }
        Ok(())
    }
}

fn error(msg: impl ToString) -> BoximeError {
    BoximeError::Ai(msg.to_string())
}

impl ModelFile {
    pub(crate) fn verify(&self, dir: &Path, quantizations: &[&str]) -> BoximeResult<()> {
        let file = Path::new(&self.file);
        if file.file_name() != Some(file.as_os_str())
            || file.extension().is_none_or(|ext| ext != "onnx")
            || !quantizations
                .iter()
                .any(|q| q.eq_ignore_ascii_case(&self.quantization))
        {
            return Err(error("invalid model filename or quantization"));
        }
        let mut reader = File::open(dir.join(file))?;
        let mut hash = Sha256::new();
        if io::copy(&mut reader, &mut hash)? == 0
            || !format!("{:x}", hash.finalize()).eq_ignore_ascii_case(&self.sha256)
        {
            return Err(error(format!(
                "invalid SHA-256 or empty model: {}",
                self.file
            )));
        }
        Ok(())
    }
}

impl ModelManifest {
    /// Both artifacts share a tokenizer, context budget and fixed KV shapes.
    pub fn load(dir: &Path, config: &QnnHtpConfig) -> BoximeResult<Self> {
        let manifest: Self =
            serde_json::from_reader(File::open(dir.join("manifest.json"))?).map_err(error)?;
        if manifest.model_name.trim().is_empty()
            || manifest.model_version.trim().is_empty()
            || !(1..=config.kv_max_len).contains(&manifest.max_context_chars)
            || config.static_seq_buckets != [1, 32]
            || config.kv_max_len != 128
            || manifest.static_seq_buckets != config.static_seq_buckets
            || manifest.kv_max_len != config.kv_max_len
            || config.htp_arch != "v81"
            || !config.enable_ep_context
            || config.backend_path.is_empty()
        {
            return Err(error("incompatible v81 model metadata or static shapes"));
        }
        manifest.qnn.verify(dir, &["W8A16", "W8A8"])?;
        if config.fallback_xnnpack {
            let cpu = manifest
                .xnnpack
                .as_ref()
                .ok_or_else(|| error("missing XNNPACK INT8 fallback"))?;
            if cpu.file == manifest.qnn.file {
                return Err(error("fallback needs a separate CPU model"));
            }
            cpu.verify(dir, &["INT8"])?;
        }
        Ok(manifest)
    }
}

#[repr(C)]
struct OrtApiBase {
    get_api: unsafe extern "C" fn(u32) -> *const OrtProviderApi,
    get_version_string: unsafe extern "C" fn() -> *const c_char,
}

type Status = *mut c_void;
// Stable prefix of OrtApi from onnxruntime_c_api.h. Omit unrelated calls
// without assuming that the host library implements the newest API version.
#[repr(C)]
struct OrtProviderApi {
    before_release_status: [*const c_void; 93],
    release_status: unsafe extern "C" fn(Status),
    before_providers: [*const c_void; 31],
    get_providers: unsafe extern "C" fn(*mut *mut *mut c_char, *mut c_int) -> Status,
    release_providers: unsafe extern "C" fn(*mut *mut c_char, c_int) -> Status,
}

pub struct OrtRuntime {
    pub version: String,
    pub providers: Vec<String>,
    pub library: Library,
}

impl OrtRuntime {
    fn supports(&self, name: &str) -> bool {
        self.providers.iter().any(|p| p.eq_ignore_ascii_case(name))
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Provider {
    QnnHtp,
    XnnpackInt8,
}

type SessionFactory = dyn FnMut(&OrtRuntime, Provider, &Path, &QnnHtpConfig) -> BoximeResult<Box<dyn AiBackend>>
    + Send;

/// Model-specific tokenization and graph I/O belong to the exported model's
/// session adapter. The adapter is invoked only for verified artifacts and
/// providers advertised by this ORT binary.
pub struct OrtDynamicBackend {
    session: Box<dyn AiBackend>,
    factory: Box<SessionFactory>,
    runtime: OrtRuntime,
    config: QnnHtpConfig,
    fallback: Option<PathBuf>,
    info: BackendInfo,
}

impl OrtDynamicBackend {
    pub fn probe(library: Option<&Path>) -> BoximeResult<OrtRuntime> {
        let path = library.unwrap_or(Path::new("libonnxruntime.so"));
        // The provider list is owned by ORT and must be freed by the same table.
        unsafe {
            let library = Library::new(path).map_err(error)?;
            let base = library
                .get::<unsafe extern "C" fn() -> *const OrtApiBase>(b"OrtGetApiBase\0")
                .map_err(error)?();
            let base = base.as_ref().ok_or_else(|| error("null OrtApiBase"))?;
            let api = (base.get_api)(16)
                .as_ref()
                .ok_or_else(|| error("ORT API 16 required"))?;
            let version = (base.get_version_string)();
            if version.is_null() {
                return Err(error("missing ORT version"));
            }
            let version = CStr::from_ptr(version).to_string_lossy().into_owned();
            let mut list = std::ptr::null_mut();
            let mut count = 0;
            let status = (api.get_providers)(&mut list, &mut count);
            if !status.is_null() {
                (api.release_status)(status);
                return Err(error("ORT provider enumeration failed"));
            }
            let mut providers = Vec::new();
            if !list.is_null() {
                for index in 0..count {
                    let ptr = *list.add(index as usize);
                    if !ptr.is_null() {
                        providers.push(CStr::from_ptr(ptr).to_string_lossy().into_owned());
                    }
                }
                let status = (api.release_providers)(list, count);
                if !status.is_null() {
                    (api.release_status)(status);
                }
            }
            Ok(OrtRuntime {
                version,
                providers,
                library,
            })
        }
    }

    /// Call off the input thread. The factory may be called again on the AI
    /// worker if the accelerator's circuit breaker trips.
    pub fn load(
        dir: &Path,
        library: Option<&Path>,
        config: QnnHtpConfig,
        factory: impl FnMut(
            &OrtRuntime,
            Provider,
            &Path,
            &QnnHtpConfig,
        ) -> BoximeResult<Box<dyn AiBackend>>
        + Send
        + 'static,
    ) -> BoximeResult<Self> {
        let model = ModelManifest::load(dir, &config)?;
        let runtime = Self::probe(library)?;
        Self::connect(dir, model, config, runtime, Box::new(factory))
    }

    fn connect(
        dir: &Path,
        model: ModelManifest,
        config: QnnHtpConfig,
        runtime: OrtRuntime,
        mut factory: Box<SessionFactory>,
    ) -> BoximeResult<Self> {
        let mut fallback = model
            .xnnpack
            .filter(|_| config.fallback_xnnpack && runtime.supports("XnnpackExecutionProvider"))
            .map(|m| dir.join(m.file));
        let primary = if runtime.supports("QNNExecutionProvider") {
            factory(
                &runtime,
                Provider::QnnHtp,
                &dir.join(model.qnn.file),
                &config,
            )
        } else {
            Err(error("QNN unavailable"))
        };
        let (name, session) = match primary {
            Ok(session) => ("QNN HTP v81", session),
            Err(e) => {
                let Some(cpu) = fallback.take() else {
                    return Err(e);
                };
                tracing::warn!(%e,"loading XNNPACK INT8");
                (
                    "XNNPACK INT8",
                    factory(&runtime, Provider::XnnpackInt8, &cpu, &config)?,
                )
            }
        };
        let info = BackendInfo {
            name: name.into(),
            max_context_chars: model.max_context_chars,
        };
        Ok(Self {
            session,
            factory,
            runtime,
            config,
            fallback,
            info,
        })
    }
}

impl AiBackend for OrtDynamicBackend {
    fn backend_info(&self) -> BackendInfo {
        self.info.clone()
    }
    fn truncate_kv_cache(&mut self, keep: usize) -> BoximeResult<()> {
        self.session.truncate_kv_cache(keep)
    }
    fn warmup_context(&mut self, context: &str) -> BoximeResult<()> {
        self.session.warmup_context(context)
    }
    fn rescore_candidates(
        &mut self,
        context: &str,
        candidates: &[String],
    ) -> BoximeResult<Vec<f32>> {
        self.session.rescore_candidates(context, candidates)
    }
    fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>> {
        self.session.predict_next_words(context, limit)
    }
    fn activate_fallback(&mut self) -> BoximeResult<bool> {
        let Some(cpu) = self.fallback.take() else {
            return Ok(false);
        };
        self.session = (self.factory)(&self.runtime, Provider::XnnpackInt8, &cpu, &self.config)?;
        self.info.name = "XNNPACK INT8".into();
        Ok(true)
    }
}

#[derive(Default)]
pub struct HeuristicMockBackend;

impl AiBackend for HeuristicMockBackend {
    fn backend_info(&self) -> BackendInfo {
        BackendInfo {
            name: "heuristic-mock".into(),
            max_context_chars: 128,
        }
    }
    fn truncate_kv_cache(&mut self, _: usize) -> BoximeResult<()> {
        Ok(())
    }
    fn rescore_candidates(
        &mut self,
        context: &str,
        candidates: &[String],
    ) -> BoximeResult<Vec<f32>> {
        let predictions = self.predict_next_words(context, 3)?;
        Ok(candidates
            .iter()
            .map(|word| {
                if predictions.contains(word) {
                    1.0
                } else if !word.is_empty() && context.ends_with(word) {
                    -0.5
                } else {
                    0.0
                }
            })
            .collect())
    }
    fn predict_next_words(&mut self, context: &str, limit: usize) -> BoximeResult<Vec<String>> {
        let words = match context.chars().last() {
            Some('你') => ["好", "们", "的"],
            Some('我') => ["想", "是", "们"],
            _ => ["的", "了", "是"],
        };
        Ok(words.into_iter().take(limit).map(str::to_owned).collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn v81_config_roundtrip() {
        let config = QnnHtpConfig::default();
        let value = serde_json::to_value(&config).unwrap();
        assert_eq!(
            value,
            serde_json::json!({
                "htp_arch":"v81", "backend_path":"libQnnHtp.so",
                "htp_performance_mode":"burst", "enable_ep_context":true,
                "static_seq_buckets":[1,32], "kv_max_len":128, "fallback_xnnpack":true
            })
        );
        assert_eq!(
            serde_json::from_value::<QnnHtpConfig>(value).unwrap(),
            config
        );
    }

    fn fixture() -> ModelManifest {
        let artifact = |file: &str, quant: &str| ModelFile {
            file: file.into(),
            sha256: format!("{:x}", Sha256::digest(file.as_bytes())),
            quantization: quant.into(),
        };
        ModelManifest {
            model_name: "tiny".into(),
            model_version: "1".into(),
            max_context_chars: 64,
            static_seq_buckets: vec![1, 32],
            kv_max_len: 128,
            qnn: artifact("v81.onnx", "W8A16"),
            xnnpack: Some(artifact("cpu.onnx", "INT8")),
        }
    }

    #[test]
    fn validate_manifest_hashes_shapes_and_cpu_policy() {
        let dir = std::env::temp_dir().join(format!("boxime-ai-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        for file in ["v81.onnx", "cpu.onnx"] {
            std::fs::write(dir.join(file), file).unwrap();
        }
        let validate = |m: ModelManifest| {
            std::fs::write(dir.join("manifest.json"), serde_json::to_vec(&m).unwrap()).unwrap();
            ModelManifest::load(&dir, &QnnHtpConfig::default())
        };
        assert!(validate(fixture()).is_ok());
        assert!(
            validate(ModelManifest {
                static_seq_buckets: vec![1, 16],
                ..fixture()
            })
            .is_err()
        );
        assert!(
            validate(ModelManifest {
                kv_max_len: 256,
                ..fixture()
            })
            .is_err()
        );
        assert!(
            validate(ModelManifest {
                xnnpack: None,
                ..fixture()
            })
            .is_err()
        );
        let mut bad = fixture();
        bad.xnnpack.as_mut().unwrap().quantization = "FP32".into();
        assert!(validate(bad).is_err());
        std::fs::write(dir.join("v81.onnx"), "corrupt").unwrap();
        assert!(validate(fixture()).is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn live_ort_probe() {
        let lib = Path::new("/usr/lib/libonnxruntime.so");
        if !lib.is_file() {
            return;
        }
        let runtime = OrtDynamicBackend::probe(Some(lib)).unwrap();
        assert!(!runtime.version.is_empty());
        assert!(runtime.supports("CPUExecutionProvider"));
        println!("ORT {} {:?}", runtime.version, runtime.providers);
    }

    #[test]
    fn qnn_failure_retries_only_xnnpack() {
        let lib = Path::new("/usr/lib/libonnxruntime.so");
        if !lib.is_file() {
            return;
        }
        let mut runtime = OrtDynamicBackend::probe(Some(lib)).unwrap();
        runtime.providers = vec![
            "QNNExecutionProvider".into(),
            "XnnpackExecutionProvider".into(),
        ];
        let mut calls = 0;
        let backend = OrtDynamicBackend::connect(
            Path::new("."),
            fixture(),
            QnnHtpConfig::default(),
            runtime,
            Box::new(move |_, provider, path, _| {
                calls += 1;
                if calls == 1 {
                    assert_eq!(provider, Provider::QnnHtp);
                    return Err(error("test init failure"));
                }
                assert_eq!(provider, Provider::XnnpackInt8);
                assert!(path.ends_with("cpu.onnx"));
                Ok(Box::new(HeuristicMockBackend))
            }),
        )
        .unwrap();
        assert_eq!(backend.backend_info().name, "XNNPACK INT8");
        assert_eq!(backend.backend_info().max_context_chars, 64);
    }

    #[test]
    fn validate_v2_ctx_manifest_cpu_only_and_qnn() {
        let dir = std::env::temp_dir().join(format!("boxime-ctx-v2-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir(&dir).unwrap();
        std::fs::write(dir.join("ctx_int8.onnx"), "int8-weights").unwrap();
        std::fs::write(
            dir.join("vocab.json"),
            r#"["<pad>","<unk>","<bos>","<eos>","你"]"#,
        )
        .unwrap();
        let sha = format!("{:x}", Sha256::digest(b"int8-weights"));
        let manifest = serde_json::json!({
            "format": "boxime-ctx-v2",
            "model_name": "BoximeCtxLM-14.1M",
            "model_version": "1",
            "max_context_chars": 96,
            "architecture": {
                "vocab_size": 16384,
                "embed_dim": 160,
                "dim": 384,
                "layers": 8,
                "heads": 6,
                "kv_heads": 2,
                "head_dim": 64,
                "kv_max_len": 48,
                "prefix_max_len": 32,
                "tree_max_nodes": 16,
                "default_context_tokens": 8,
                "has_cache_positions": true
            },
            "tokenizer": { "file": "vocab.json", "pad_id": 0, "unk_id": 1, "bos_id": 2, "eos_id": 3 },
            "cpu": { "file": "ctx_int8.onnx", "sha256": sha, "quantization": "INT8", "dynamic_seq": true }
        });
        std::fs::write(dir.join("manifest.json"), manifest.to_string()).unwrap();
        match LoadedManifest::load(&dir, &QnnHtpConfig::default()).unwrap() {
            LoadedManifest::V2(m) => {
                assert_eq!(m.architecture.kv_max_len, 48);
                assert_eq!(m.architecture.tree_max_nodes, 16);
                assert!(m.qnn.is_none());
            }
            LoadedManifest::V1(_) => panic!("expected V2 manifest"),
        }
        assert!(crate::BoximeLmBackend::validate_files(&dir, &QnnHtpConfig::default()).is_err());
        let mut manifest = manifest;
        manifest["architecture"]["vocab_size"] = 5.into();
        std::fs::write(dir.join("manifest.json"), manifest.to_string()).unwrap();
        crate::BoximeLmBackend::validate_files(&dir, &QnnHtpConfig::default()).unwrap();
        manifest["architecture"]["layers"] = u64::MAX.into();
        std::fs::write(dir.join("manifest.json"), manifest.to_string()).unwrap();
        assert!(LoadedManifest::load(&dir, &QnnHtpConfig::default()).is_err());
        manifest["architecture"]["layers"] = 8.into();
        std::fs::write(dir.join("manifest.json"), manifest.to_string()).unwrap();
        // Corrupt file must fail hash verification.
        std::fs::write(dir.join("ctx_int8.onnx"), "tampered").unwrap();
        assert!(LoadedManifest::load(&dir, &QnnHtpConfig::default()).is_err());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
