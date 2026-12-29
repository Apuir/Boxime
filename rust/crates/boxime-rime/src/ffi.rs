//! Official rime_api.h ABI. Bool is a C int, including in the function table.
use boxime_core::{BoximeError, BoximeResult};
use libloading::Library;
use std::{
    ffi::{CStr, c_char, c_int, c_void},
    mem::{offset_of, size_of},
    path::Path,
};

pub type RimeSessionId = usize;
pub type RimeNotificationHandler =
    Option<unsafe extern "C" fn(*mut c_void, RimeSessionId, *const c_char, *const c_char)>;
pub type RimeLogHandler =
    Option<unsafe extern "C" fn(*mut c_void, c_int, *const c_char, c_int, *const c_char)>;

#[repr(C)]
pub struct RimeTraits {
    pub data_size: c_int,
    pub shared_data_dir: *const c_char,
    pub user_data_dir: *const c_char,
    pub distribution_name: *const c_char,
    pub distribution_code_name: *const c_char,
    pub distribution_version: *const c_char,
    pub app_name: *const c_char,
    pub modules: *mut *const c_char,
    pub min_log_level: c_int,
    pub log_dir: *const c_char,
    pub prebuilt_data_dir: *const c_char,
    pub staging_dir: *const c_char,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeComposition {
    pub length: c_int,
    pub cursor_pos: c_int,
    pub sel_start: c_int,
    pub sel_end: c_int,
    pub preedit: *mut c_char,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeCandidate {
    pub text: *mut c_char,
    pub comment: *mut c_char,
    pub reserved: *mut c_void,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeMenu {
    pub page_size: c_int,
    pub page_no: c_int,
    pub is_last_page: c_int,
    pub highlighted_candidate_index: c_int,
    pub num_candidates: c_int,
    pub candidates: *mut RimeCandidate,
    pub select_keys: *mut c_char,
}

#[repr(C)]
pub struct RimeCommit {
    pub data_size: c_int,
    pub text: *mut c_char,
}

#[repr(C)]
pub struct RimeContext {
    pub data_size: c_int,
    pub composition: RimeComposition,
    pub menu: RimeMenu,
    pub commit_text_preview: *mut c_char,
    pub select_labels: *mut *mut c_char,
}

#[repr(C)]
pub struct RimeCandidatePreview {
    pub data_size: c_int,
    pub text_before_selection: *mut c_char,
    pub selected_text: *mut c_char,
    pub text_after_selection: *mut c_char,
}

#[repr(C)]
pub struct RimeStatus {
    pub data_size: c_int,
    pub schema_id: *mut c_char,
    pub schema_name: *mut c_char,
    pub is_disabled: c_int,
    pub is_composing: c_int,
    pub is_ascii_mode: c_int,
    pub is_full_shape: c_int,
    pub is_simplified: c_int,
    pub is_traditional: c_int,
    pub is_ascii_punct: c_int,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeCandidateListIterator {
    pub ptr: *mut c_void,
    pub index: c_int,
    pub candidate: RimeCandidate,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeConfig {
    pub ptr: *mut c_void,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeConfigIterator {
    pub list: *mut c_void,
    pub map: *mut c_void,
    pub index: c_int,
    pub key: *const c_char,
    pub path: *const c_char,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeSchemaListItem {
    pub schema_id: *mut c_char,
    pub name: *mut c_char,
    pub reserved: *mut c_void,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeSchemaList {
    pub size: usize,
    pub list: *mut RimeSchemaListItem,
}

#[repr(C)]
#[derive(Default)]
pub struct RimeStringSlice {
    pub str: *const c_char,
    pub length: usize,
}

#[repr(C)]
pub struct RimeCustomApi {
    pub data_size: c_int,
}

#[repr(C)]
pub struct RimeModule {
    pub data_size: c_int,
    pub module_name: *const c_char,
    pub initialize: Option<unsafe extern "C" fn()>,
    pub finalize: Option<unsafe extern "C" fn()>,
    pub get_api: Option<unsafe extern "C" fn() -> *mut RimeCustomApi>,
}

#[repr(C)]
pub struct RimeApi {
    pub data_size: c_int,
    pub setup: Option<unsafe extern "C" fn(*mut RimeTraits)>,
    pub set_notification_handler:
        Option<unsafe extern "C" fn(RimeNotificationHandler, *mut c_void)>,
    pub initialize: Option<unsafe extern "C" fn(*mut RimeTraits)>,
    pub finalize: Option<unsafe extern "C" fn()>,
    pub start_maintenance: Option<unsafe extern "C" fn(c_int) -> c_int>,
    pub is_maintenance_mode: Option<unsafe extern "C" fn() -> c_int>,
    pub join_maintenance_thread: Option<unsafe extern "C" fn()>,
    pub deployer_initialize: Option<unsafe extern "C" fn(*mut RimeTraits)>,
    pub prebuild: Option<unsafe extern "C" fn() -> c_int>,
    pub deploy: Option<unsafe extern "C" fn() -> c_int>,
    pub deploy_schema: Option<unsafe extern "C" fn(*const c_char) -> c_int>,
    pub deploy_config_file: Option<unsafe extern "C" fn(*const c_char, *const c_char) -> c_int>,
    pub sync_user_data: Option<unsafe extern "C" fn() -> c_int>,
    pub create_session: Option<unsafe extern "C" fn() -> RimeSessionId>,
    pub find_session: Option<unsafe extern "C" fn(RimeSessionId) -> c_int>,
    pub destroy_session: Option<unsafe extern "C" fn(RimeSessionId) -> c_int>,
    pub cleanup_stale_sessions: Option<unsafe extern "C" fn()>,
    pub cleanup_all_sessions: Option<unsafe extern "C" fn()>,
    pub process_key: Option<unsafe extern "C" fn(RimeSessionId, c_int, c_int) -> c_int>,
    pub commit_composition: Option<unsafe extern "C" fn(RimeSessionId) -> c_int>,
    pub clear_composition: Option<unsafe extern "C" fn(RimeSessionId)>,
    pub get_commit: Option<unsafe extern "C" fn(RimeSessionId, *mut RimeCommit) -> c_int>,
    pub free_commit: Option<unsafe extern "C" fn(*mut RimeCommit) -> c_int>,
    pub get_context: Option<unsafe extern "C" fn(RimeSessionId, *mut RimeContext) -> c_int>,
    pub free_context: Option<unsafe extern "C" fn(*mut RimeContext) -> c_int>,
    pub get_status: Option<unsafe extern "C" fn(RimeSessionId, *mut RimeStatus) -> c_int>,
    pub free_status: Option<unsafe extern "C" fn(*mut RimeStatus) -> c_int>,
    pub set_option: Option<unsafe extern "C" fn(RimeSessionId, *const c_char, c_int)>,
    pub get_option: Option<unsafe extern "C" fn(RimeSessionId, *const c_char) -> c_int>,
    pub set_property: Option<unsafe extern "C" fn(RimeSessionId, *const c_char, *const c_char)>,
    pub get_property:
        Option<unsafe extern "C" fn(RimeSessionId, *const c_char, *mut c_char, usize) -> c_int>,
    pub get_schema_list: Option<unsafe extern "C" fn(*mut RimeSchemaList) -> c_int>,
    pub free_schema_list: Option<unsafe extern "C" fn(*mut RimeSchemaList)>,
    pub get_current_schema:
        Option<unsafe extern "C" fn(RimeSessionId, *mut c_char, usize) -> c_int>,
    pub select_schema: Option<unsafe extern "C" fn(RimeSessionId, *const c_char) -> c_int>,
    pub schema_open: Option<unsafe extern "C" fn(*const c_char, *mut RimeConfig) -> c_int>,
    pub config_open: Option<unsafe extern "C" fn(*const c_char, *mut RimeConfig) -> c_int>,
    pub config_close: Option<unsafe extern "C" fn(*mut RimeConfig) -> c_int>,
    pub config_get_bool:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut c_int) -> c_int>,
    pub config_get_int:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut c_int) -> c_int>,
    pub config_get_double:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut f64) -> c_int>,
    pub config_get_string:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut c_char, usize) -> c_int>,
    pub config_get_cstring:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> *const c_char>,
    pub config_update_signature:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> c_int>,
    pub config_begin_map: Option<
        unsafe extern "C" fn(*mut RimeConfigIterator, *mut RimeConfig, *const c_char) -> c_int,
    >,
    pub config_next: Option<unsafe extern "C" fn(*mut RimeConfigIterator) -> c_int>,
    pub config_end: Option<unsafe extern "C" fn(*mut RimeConfigIterator)>,
    pub simulate_key_sequence: Option<unsafe extern "C" fn(RimeSessionId, *const c_char) -> c_int>,
    pub register_module: Option<unsafe extern "C" fn(*mut RimeModule) -> c_int>,
    pub find_module: Option<unsafe extern "C" fn(*const c_char) -> *mut RimeModule>,
    pub run_task: Option<unsafe extern "C" fn(*const c_char) -> c_int>,
    pub get_shared_data_dir: Option<unsafe extern "C" fn() -> *const c_char>,
    pub get_user_data_dir: Option<unsafe extern "C" fn() -> *const c_char>,
    pub get_sync_dir: Option<unsafe extern "C" fn() -> *const c_char>,
    pub get_user_id: Option<unsafe extern "C" fn() -> *const c_char>,
    pub get_user_data_sync_dir: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub config_init: Option<unsafe extern "C" fn(*mut RimeConfig) -> c_int>,
    pub config_load_string: Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> c_int>,
    pub config_set_bool:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, c_int) -> c_int>,
    pub config_set_int:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, c_int) -> c_int>,
    pub config_set_double:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, f64) -> c_int>,
    pub config_set_string:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *const c_char) -> c_int>,
    pub config_get_item:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut RimeConfig) -> c_int>,
    pub config_set_item:
        Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char, *mut RimeConfig) -> c_int>,
    pub config_clear: Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> c_int>,
    pub config_create_list: Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> c_int>,
    pub config_create_map: Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> c_int>,
    pub config_list_size: Option<unsafe extern "C" fn(*mut RimeConfig, *const c_char) -> usize>,
    pub config_begin_list: Option<
        unsafe extern "C" fn(*mut RimeConfigIterator, *mut RimeConfig, *const c_char) -> c_int,
    >,
    pub get_input: Option<unsafe extern "C" fn(RimeSessionId) -> *const c_char>,
    pub get_caret_pos: Option<unsafe extern "C" fn(RimeSessionId) -> usize>,
    pub select_candidate: Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub get_version: Option<unsafe extern "C" fn() -> *const c_char>,
    pub set_caret_pos: Option<unsafe extern "C" fn(RimeSessionId, usize)>,
    pub select_candidate_on_current_page:
        Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub candidate_list_begin:
        Option<unsafe extern "C" fn(RimeSessionId, *mut RimeCandidateListIterator) -> c_int>,
    pub candidate_list_next: Option<unsafe extern "C" fn(*mut RimeCandidateListIterator) -> c_int>,
    pub candidate_list_end: Option<unsafe extern "C" fn(*mut RimeCandidateListIterator)>,
    pub user_config_open: Option<unsafe extern "C" fn(*const c_char, *mut RimeConfig) -> c_int>,
    pub candidate_list_from_index:
        Option<unsafe extern "C" fn(RimeSessionId, *mut RimeCandidateListIterator, c_int) -> c_int>,
    pub get_prebuilt_data_dir: Option<unsafe extern "C" fn() -> *const c_char>,
    pub get_staging_dir: Option<unsafe extern "C" fn() -> *const c_char>,
    pub commit_proto: Option<unsafe extern "C" fn(RimeSessionId, *mut c_void)>,
    pub context_proto: Option<unsafe extern "C" fn(RimeSessionId, *mut c_void)>,
    pub status_proto: Option<unsafe extern "C" fn(RimeSessionId, *mut c_void)>,
    pub get_state_label:
        Option<unsafe extern "C" fn(RimeSessionId, *const c_char, c_int) -> *const c_char>,
    pub delete_candidate: Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub delete_candidate_on_current_page:
        Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub get_state_label_abbreviated:
        Option<unsafe extern "C" fn(RimeSessionId, *const c_char, c_int, c_int) -> RimeStringSlice>,
    pub set_input: Option<unsafe extern "C" fn(RimeSessionId, *const c_char) -> c_int>,
    pub get_shared_data_dir_s: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub get_user_data_dir_s: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub get_prebuilt_data_dir_s: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub get_staging_dir_s: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub get_sync_dir_s: Option<unsafe extern "C" fn(*mut c_char, usize)>,
    pub highlight_candidate: Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub highlight_candidate_on_current_page:
        Option<unsafe extern "C" fn(RimeSessionId, usize) -> c_int>,
    pub change_page: Option<unsafe extern "C" fn(RimeSessionId, c_int) -> c_int>,
    pub get_candidate_preview:
        Option<unsafe extern "C" fn(RimeSessionId, *mut RimeCandidatePreview) -> c_int>,
    pub free_candidate_preview: Option<unsafe extern "C" fn(*mut RimeCandidatePreview) -> c_int>,
    pub set_log_handler: Option<unsafe extern "C" fn(RimeLogHandler, *mut c_void)>,
}

macro_rules! versioned {
    ($($ty:ty),*) => {$(
        impl Default for $ty {
            fn default() -> Self {
                // These C records contain only integers, raw pointers and nullable callbacks.
                let mut value: Self = unsafe { std::mem::zeroed() };
                value.data_size = (size_of::<Self>() - size_of::<c_int>()) as c_int;
                value
            }
        }
    )*};
}
versioned!(
    RimeTraits,
    RimeCommit,
    RimeContext,
    RimeCandidatePreview,
    RimeStatus,
    RimeCustomApi,
    RimeModule,
    RimeApi
);

pub struct RimeLibrary {
    pub(crate) api: RimeApi,
    _lib: Library,
}

impl RimeLibrary {
    /// Only pass trusted, upstream-compatible shared libraries.
    pub fn load(custom: Option<&Path>) -> BoximeResult<Self> {
        let mut errors = Vec::new();
        for path in custom
            .into_iter()
            .chain([Path::new("librime.so.1"), Path::new("librime.so")])
        {
            match Self::load_exact(path) {
                Ok(lib) => return Ok(lib),
                Err(e) => errors.push(e.to_string()),
            }
        }
        Err(BoximeError::Rime(errors.join(", ")))
    }

    pub fn load_exact(path: &Path) -> BoximeResult<Self> {
        let error = |e: libloading::Error| BoximeError::Rime(e.to_string());
        // Never form a Rust reference to the full table in a possibly older
        // library. Missing trailing callbacks stay null (RIME_API_AVAILABLE).
        unsafe {
            // Rime's native modules register process-exit destructors. Their
            // callbacks must remain mapped after the last session finalizes.
            #[cfg(any(target_os = "linux", target_os = "android"))]
            let lib: Library = {
                use libloading::os::unix::{Library as UnixLibrary, RTLD_NOW};
                const RTLD_NODELETE: c_int = 0x1000;
                UnixLibrary::open(Some(path), RTLD_NOW | RTLD_NODELETE)
                    .map_err(error)?
                    .into()
            };
            #[cfg(not(any(target_os = "linux", target_os = "android")))]
            let lib = Library::new(path).map_err(error)?;
            let get = lib
                .get::<unsafe extern "C" fn() -> *const RimeApi>(b"rime_get_api\0")
                .map_err(error)?;
            let table = get();
            if table.is_null() {
                return Err(BoximeError::Rime("null rime_get_api".into()));
            }
            let bytes = (*table).data_size.max(0) as usize + size_of::<c_int>();
            if bytes < offset_of!(RimeApi, get_version) + size_of::<usize>()
                || !bytes.is_multiple_of(size_of::<usize>())
            {
                return Err(BoximeError::Rime("incompatible RimeApi size".into()));
            }
            let mut api = RimeApi::default();
            std::ptr::copy_nonoverlapping(
                table.cast::<u8>(),
                (&raw mut api).cast::<u8>(),
                bytes.min(size_of::<RimeApi>()),
            );
            if api.get_version.is_none() {
                return Err(BoximeError::Rime("missing get_version".into()));
            }
            Ok(Self { api, _lib: lib })
        }
    }

    pub fn get_version(&self) -> BoximeResult<String> {
        // Returned string is owned by the library.
        let ptr = unsafe { (self.api.get_version.unwrap())() };
        if ptr.is_null() {
            return Err(BoximeError::Rime("null version".into()));
        }
        Ok(unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upstream_layout() {
        let p = size_of::<usize>();
        assert_eq!(size_of::<RimeApi>(), 102 * p);
        assert_eq!(offset_of!(RimeApi, get_version), 73 * p);
        assert_eq!(offset_of!(RimeApi, candidate_list_from_index), 80 * p);
        assert_eq!(offset_of!(RimeApi, set_input), 90 * p);
        assert_eq!(size_of::<RimeTraits>(), 12 * p);
        assert_eq!(size_of::<RimeCommit>(), 2 * p);
        assert_eq!(size_of::<RimeCandidate>(), 3 * p);
        assert_eq!(size_of::<RimeSchemaList>(), 2 * p);
        assert_eq!(size_of::<RimeSchemaListItem>(), 3 * p);
        assert_eq!(size_of::<RimeCandidateListIterator>(), 5 * p);
        assert_eq!(size_of::<RimeComposition>(), 16 + p);
        assert_eq!(size_of::<RimeMenu>(), if p == 8 { 40 } else { 28 });
        assert_eq!(size_of::<RimeContext>(), if p == 8 { 88 } else { 60 });
        assert_eq!(size_of::<RimeStatus>(), if p == 8 { 56 } else { 40 });
        assert_eq!(
            RimeContext::default().data_size as usize + 4,
            size_of::<RimeContext>()
        );
        assert_eq!(
            RimeTraits::default().data_size as usize + 4,
            size_of::<RimeTraits>()
        );
    }

    #[test]
    fn live_version() {
        let path = Path::new("/usr/lib/librime.so.1");
        if !path.exists() {
            return;
        }
        let lib = RimeLibrary::load_exact(path).unwrap();
        let version = lib.get_version().unwrap();
        assert!(version.starts_with(|c: char| c.is_ascii_digit()));
        println!("librime {version}");
    }
}
