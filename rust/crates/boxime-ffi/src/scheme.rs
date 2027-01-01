use std::{
    fs::{self, File},
    io::{self, Write},
    path::Path,
    sync::atomic::{AtomicU64, Ordering},
};

/// # Safety
/// A non-null scheme must be readable through its NUL terminator.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn boxime_shuangpin_validate(scheme: *const std::ffi::c_char) -> bool {
    if scheme.is_null() {
        return false;
    }
    super::guard(|| {
        let value = unsafe { std::ffi::CStr::from_ptr(scheme) }.to_str().ok()?;
        Some(value.is_empty() || boxime_engine::Shuangpin::parse(value).is_some())
    })
}

pub(super) fn install(dst: &Path, bytes: &[u8]) -> io::Result<()> {
    // Concurrent settings and IME deployments must never share a temporary
    // inode. A rename by one writer could otherwise expose the other's writes.
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let (tmp, mut file) = loop {
        let serial = SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp = dst.with_extension(format!("bxlex.{}.{serial}.tmp", std::process::id()));
        match File::create_new(&tmp) {
            Ok(file) => break (tmp, file),
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        }
    };
    let result = file.write_all(bytes).and_then(|_| file.sync_all());
    drop(file);
    result.and_then(|_| fs::rename(&tmp, dst)).inspect_err(|_| {
        let _ = fs::remove_file(tmp);
    })
}

/// # Safety
/// The caller holds an open, read-only descriptor to an immutable staged file
/// until this call returns. No pointer to Java memory is retained.
#[cfg(any(target_os = "android", all(test, unix)))]
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_com_boxime_ime_BoximeSchemeManager_validateLexicon(
    _env: *mut std::ffi::c_void,
    _instance: *mut std::ffi::c_void,
    fd: i32,
) -> u8 {
    use std::os::fd::BorrowedFd;
    if fd < 0 {
        return 0;
    }
    super::guard(|| {
        // SAFETY: the ParcelFileDescriptor stays open during this call.
        let borrowed = unsafe { BorrowedFd::borrow_raw(fd) };
        let file = File::from(borrowed.try_clone_to_owned().ok()?);
        Some(u8::from(
            boxime_lexicon::MmapLexicon::open_file(&file).is_ok(),
        ))
    })
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::fd::AsRawFd;

    #[test]
    fn replacing_a_mapped_file_preserves_its_reader_and_validates_the_new_file() {
        let path = std::env::temp_dir().join(format!("boxime-{}-deploy", std::process::id()));
        fs::create_dir(&path).unwrap();
        let dst = path.join("test.bxlex");
        let mut builder = boxime_lexicon::LexiconBuilder::new();
        builder.add_english("Hello", 1.).unwrap();
        install(&dst, &builder.build().unwrap()).unwrap();
        let reader = File::open(&dst).unwrap();
        let check = |file: &File| {
            // SAFETY: the test retains an immutable open file descriptor.
            unsafe {
                Java_com_boxime_ime_BoximeSchemeManager_validateLexicon(
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                    file.as_raw_fd(),
                )
            }
        };
        assert_eq!(check(&reader), 1);
        std::thread::scope(|s| {
            for i in 0..8 {
                let path = &dst;
                s.spawn(move || install(path, &vec![i; 8192]).unwrap());
            }
        });
        assert_eq!(check(&reader), 1);
        assert_eq!(check(&File::open(&dst).unwrap()), 0);
        let data = fs::read(&dst).unwrap();
        assert_eq!(data, vec![data[0]; 8192]);
        assert_eq!(fs::read_dir(&path).unwrap().count(), 1);
        fs::remove_dir_all(path).unwrap();
    }
}
