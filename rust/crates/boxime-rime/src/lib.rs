//! Official upstream rime/librime C-API adapter (dynamic dlopen, dedicated worker thread).
pub mod ffi;
pub mod worker;
pub use ffi::RimeLibrary;
pub use worker::*;
