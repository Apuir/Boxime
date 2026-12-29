use crate::ffi::{RimeCommit, RimeContext, RimeLibrary, RimeSchemaList, RimeSessionId, RimeTraits};
use boxime_core::{
    BoximeError, BoximeResult, Candidate, CandidateKind, CandidateSource, GenerationId,
};
use crossbeam_channel::{Receiver, Sender, bounded, unbounded};
use std::{
    ffi::{CStr, CString, c_char},
    path::PathBuf,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicU64, Ordering},
    },
    thread::{self, JoinHandle},
};

#[derive(Debug)]
pub enum RimeCommand {
    Deploy {
        shared_data_dir: PathBuf,
        user_data_dir: PathBuf,
    },
    SelectSchema(String),
    ProcessKey {
        keycode: i32,
        mask: i32,
    },
    SetInput(String),
    SelectCandidate(usize),
    ClearComposition,
    SetOption {
        name: String,
        value: bool,
    },
    ListSchemas,
    GetVersion,
    Shutdown,
}

#[derive(Debug, Default)]
pub struct RimeFrame {
    pub handled: bool,
    pub raw_input: String,
    pub preedit: String,
    pub committed_text: Option<String>,
    pub candidates: Vec<Candidate>,
}

#[derive(Debug)]
pub enum RimeStatus {
    Unavailable(String),
    Stale,
    Ready,
    Frame(RimeFrame),
    Schemas(Vec<(String, String)>),
    Version(String),
    Shutdown,
}

pub type Reply = BoximeResult<RimeStatus>;
struct Request {
    generation: GenerationId,
    command: RimeCommand,
    reply: Sender<Reply>,
}

pub struct RimeWorker {
    sender: Sender<Request>,
    latest: Arc<AtomicU64>,
    thread: Option<JoinHandle<()>>,
}

impl RimeWorker {
    pub fn spawn(custom_library: Option<PathBuf>) -> BoximeResult<Self> {
        Self::start(move || RimeLibrary::load(custom_library.as_deref()))
    }

    fn start(
        load: impl FnOnce() -> BoximeResult<RimeLibrary> + Send + 'static,
    ) -> BoximeResult<Self> {
        let (sender, receiver) = unbounded::<Request>();
        let latest = Arc::new(AtomicU64::new(0));
        let current = latest.clone();
        let thread = thread::Builder::new()
            .name("boxime-rime".into())
            .spawn(move || {
                let mut runtime = load().map(Session::new).map_err(|e| {
                    tracing::warn!(%e,"librime unavailable");
                    e.to_string()
                });
                for request in receiver {
                    if matches!(request.command, RimeCommand::Shutdown) {
                        let _ = request.reply.send(Ok(RimeStatus::Shutdown));
                        break;
                    }
                    let stale = || request.generation.0 < current.load(Ordering::Acquire);
                    let result = if stale() {
                        Ok(RimeStatus::Stale)
                    } else {
                        match &mut runtime {
                            Ok(session) => session.execute(request.command),
                            Err(reason) => Ok(RimeStatus::Unavailable(reason.clone())),
                        }
                    };
                    let _ = request.reply.send(if stale() {
                        Ok(RimeStatus::Stale)
                    } else {
                        result
                    });
                }
            })?;
        Ok(Self {
            sender,
            latest,
            thread: Some(thread),
        })
    }

    /// Incremental commands that depend on one another must share a generation.
    /// Use SetInput for a replacement composing buffer.
    pub fn submit(
        &self,
        generation: GenerationId,
        command: RimeCommand,
    ) -> BoximeResult<Receiver<Reply>> {
        self.cancel_before(generation);
        let (reply, rx) = bounded(1);
        self.sender
            .send(Request {
                generation,
                command,
                reply,
            })
            .map_err(|_| BoximeError::Rime("worker stopped".into()))?;
        Ok(rx)
    }

    pub fn cancel_before(&self, generation: GenerationId) {
        self.latest.fetch_max(generation.0, Ordering::AcqRel);
    }
}

impl Drop for RimeWorker {
    fn drop(&mut self) {
        self.cancel_before(GenerationId(u64::MAX));
        let _ = self.submit(GenerationId::default(), RimeCommand::Shutdown);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

// setup, initialize and finalize affect process-wide state in librime.
static DEPLOYMENT: Mutex<()> = Mutex::new(());
struct Session {
    lib: RimeLibrary,
    id: RimeSessionId,
    deployment: Option<MutexGuard<'static, ()>>,
    dirs: Option<(CString, CString)>,
}

macro_rules! required {
    ($api:expr, $name:ident) => {
        $api.$name.ok_or_else(|| {
            BoximeError::Rime(concat!("missing librime ", stringify!($name)).into())
        })?
    };
}
fn cstring(value: impl Into<Vec<u8>>) -> BoximeResult<CString> {
    CString::new(value).map_err(|e| BoximeError::InvalidArgument(e.to_string()))
}
unsafe fn copy_str(ptr: *const c_char) -> String {
    if ptr.is_null() {
        String::new()
    } else {
        unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned()
    }
}

impl Session {
    fn new(lib: RimeLibrary) -> Self {
        Self {
            lib,
            id: 0,
            deployment: None,
            dirs: None,
        }
    }

    fn close(&mut self) {
        if self.deployment.is_some() {
            // Paired callbacks are validated before taking ownership.
            unsafe {
                if self.id != 0 {
                    (self.lib.api.destroy_session.unwrap())(self.id);
                }
                (self.lib.api.finalize.unwrap())();
            }
            self.id = 0;
            self.dirs = None;
            self.deployment = None;
        }
    }

    fn deploy(&mut self, shared: PathBuf, user: PathBuf) -> Reply {
        let shared = cstring(shared.as_os_str().as_encoded_bytes())?;
        std::fs::create_dir_all(&user)?;
        let user = cstring(user.as_os_str().as_encoded_bytes())?;
        self.close();
        let api = &self.lib.api;
        let setup = required!(api, setup);
        let initialize = required!(api, initialize);
        let create = required!(api, create_session);
        let _ = required!(api, finalize);
        let _ = required!(api, destroy_session);
        let maintenance = required!(api, start_maintenance);
        let join = required!(api, join_maintenance_thread);
        self.deployment = Some(
            DEPLOYMENT
                .try_lock()
                .map_err(|_| BoximeError::Rime("librime already in use".into()))?,
        );
        let mut traits = RimeTraits {
            app_name: c"rime.boxime".as_ptr(),
            shared_data_dir: shared.as_ptr(),
            user_data_dir: user.as_ptr(),
            min_log_level: 2,
            log_dir: c"".as_ptr(),
            ..Default::default()
        };
        self.dirs = Some((shared, user));
        // A session can only see deployed schemas after maintenance has joined.
        unsafe {
            setup(&mut traits);
            initialize(&mut traits);
            if maintenance(1) != 0 {
                join();
            }
            self.id = create();
        }
        if self.id == 0 {
            self.close();
            return Err(BoximeError::Rime("create_session failed".into()));
        }
        Ok(RimeStatus::Ready)
    }

    fn execute(&mut self, command: RimeCommand) -> Reply {
        use RimeCommand::*;
        let api = &self.lib.api;
        let id = self.id;
        // Temporary C strings live across the FFI calls. Only this thread edits id.
        let handled = unsafe {
            match command {
                GetVersion => return self.lib.get_version().map(RimeStatus::Version),
                Deploy {
                    shared_data_dir,
                    user_data_dir,
                } => return self.deploy(shared_data_dir, user_data_dir),
                Shutdown => return Ok(RimeStatus::Shutdown),
                _ if id == 0 => {
                    return Err(BoximeError::Rime("deploy before opening a session".into()));
                }
                ListSchemas => {
                    let free = required!(api, free_schema_list);
                    let mut list = RimeSchemaList::default();
                    if required!(api, get_schema_list)(&mut list) == 0 {
                        return Err(BoximeError::Rime("get_schema_list failed".into()));
                    }
                    let mut schemas = Vec::new();
                    if !list.list.is_null() {
                        for item in std::slice::from_raw_parts(list.list, list.size) {
                            schemas.push((copy_str(item.schema_id), copy_str(item.name)));
                        }
                    }
                    free(&mut list);
                    return Ok(RimeStatus::Schemas(schemas));
                }
                SelectSchema(name) => {
                    required!(api, select_schema)(id, cstring(name)?.as_ptr()) != 0
                }
                ProcessKey { keycode, mask } => required!(api, process_key)(id, keycode, mask) != 0,
                SetInput(input) => required!(api, set_input)(id, cstring(input)?.as_ptr()) != 0,
                SelectCandidate(index) => required!(api, select_candidate)(id, index) != 0,
                ClearComposition => {
                    required!(api, clear_composition)(id);
                    true
                }
                SetOption { name, value } => {
                    required!(api, set_option)(id, cstring(name)?.as_ptr(), value.into());
                    true
                }
            }
        };
        self.frame(handled).map(RimeStatus::Frame)
    }

    fn frame(&self, handled: bool) -> BoximeResult<RimeFrame> {
        let api = &self.lib.api;
        let mut commit = RimeCommit::default();
        let mut ctx = RimeContext::default();
        let free_commit = required!(api, free_commit);
        let free_context = required!(api, free_context);
        let mut frame = RimeFrame {
            handled,
            ..Default::default()
        };
        // Copy just the current page, before freeing any of librime's buffers.
        unsafe {
            if required!(api, get_commit)(self.id, &mut commit) != 0 {
                frame.committed_text = Some(copy_str(commit.text));
                free_commit(&mut commit);
            }
            frame.raw_input = copy_str(required!(api, get_input)(self.id));
            if required!(api, get_context)(self.id, &mut ctx) != 0 {
                frame.preedit = copy_str(ctx.composition.preedit);
                let menu = &ctx.menu;
                if !menu.candidates.is_null() {
                    let start = menu.page_size.max(0) as u64 * menu.page_no.max(0) as u64;
                    for i in 0..menu.num_candidates.max(0) as usize {
                        let item = &*menu.candidates.add(i);
                        let comment = copy_str(item.comment);
                        frame.candidates.push(Candidate {
                            id: start + i as u64,
                            text: copy_str(item.text),
                            comment: (!comment.is_empty()).then_some(comment),
                            pinyin: None,
                            consumed_len: frame.raw_input.len(),
                            syllable_count: 0,
                            score: -(i as f32),
                            kind: CandidateKind::RimeNative,
                            source: CandidateSource::RimeEngine,
                            is_abbreviation: false,
                            is_pinned_emoji: false,
                            user_preference: 0.,
                        });
                    }
                }
                free_context(&mut ctx);
            }
        }
        Ok(frame)
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stale_work_skipped_even_when_unavailable() {
        let worker = RimeWorker::start(|| Err(BoximeError::Rime("missing".into()))).unwrap();
        worker.cancel_before(GenerationId(3));
        let request = |n| {
            worker
                .submit(GenerationId(n), RimeCommand::GetVersion)
                .unwrap()
                .recv()
                .unwrap()
                .unwrap()
        };
        assert!(matches!(request(1), RimeStatus::Stale));
        assert!(matches!(request(3), RimeStatus::Unavailable(_)));
    }

    #[test]
    fn worker_version_without_deployment() {
        if !std::path::Path::new("/usr/lib/librime.so.1").exists() {
            return;
        }
        let worker = RimeWorker::spawn(None).unwrap();
        let status = worker
            .submit(GenerationId(1), RimeCommand::GetVersion)
            .unwrap()
            .recv()
            .unwrap()
            .unwrap();
        assert!(matches!(status,RimeStatus::Version(v) if !v.is_empty()));
    }

    #[test]
    fn live_session_roundtrip() {
        use RimeCommand::*;
        let shared = PathBuf::from("/usr/share/rime-data");
        if !std::path::Path::new("/usr/lib/librime.so.1").exists()
            || !shared.join("build/luna_pinyin.schema.yaml").is_file()
        {
            return;
        }
        let user = std::env::temp_dir().join(format!("boxime-rime-{}", std::process::id()));
        std::fs::create_dir(&user).unwrap();
        std::fs::write(
            user.join("default.custom.yaml"),
            "patch:\n  schema_list:\n    - schema: luna_pinyin\n",
        )
        .unwrap();
        let worker = RimeWorker::spawn(None).unwrap();
        let request = |cmd| {
            worker
                .submit(GenerationId(1), cmd)
                .unwrap()
                .recv()
                .unwrap()
                .unwrap()
        };
        assert!(matches!(
            request(Deploy {
                shared_data_dir: shared,
                user_data_dir: user.clone()
            }),
            RimeStatus::Ready
        ));
        assert!(
            matches!(request(ListSchemas),RimeStatus::Schemas(schemas) if schemas.iter().any(|s| s.0=="luna_pinyin"))
        );
        assert!(
            matches!(request(SelectSchema("luna_pinyin".into())),RimeStatus::Frame(f) if f.handled)
        );
        request(SetOption {
            name: "ascii_mode".into(),
            value: false,
        });
        assert!(
            matches!(request(ProcessKey{keycode:110,mask:0}),RimeStatus::Frame(f) if f.raw_input=="n")
        );
        assert!(matches!(request(ClearComposition),RimeStatus::Frame(f) if f.raw_input.is_empty()));
        assert!(
            matches!(request(SetInput("nihao".into())),RimeStatus::Frame(f) if f.raw_input=="nihao" && !f.candidates.is_empty())
        );
        assert!(
            matches!(request(SelectCandidate(0)),RimeStatus::Frame(f) if f.committed_text.is_some())
        );
        drop(worker);
        std::fs::remove_dir_all(user).unwrap();
    }
}
