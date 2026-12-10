//! Contract of the mobile data-directory FFI.
//!
//! Mobile hosts cannot pass `--data-dir` (no argv) and cannot set environment
//! variables for the app process, so Dart resolves the sandbox path and calls
//! this entry point once per worker isolate before touching the store.
//!
//! The pin is process-wide and permanent, so the contract is one ordered test:
//! refusals first, then the successful pin (and the idempotent repeat embedders
//! make on every isolate). Splitting it would let the successful case pin the
//! process before the refusal assertions run.

use std::ffi::CString;

use xenterm_bridge::xenterm_set_data_dir;

#[test]
fn contract_refuses_bad_paths_then_pins_the_sandbox() {
    unsafe {
        assert_eq!(xenterm_set_data_dir(std::ptr::null()), 0);

        let empty = CString::new("").unwrap();
        assert_eq!(xenterm_set_data_dir(empty.as_ptr()), 0);

        let file =
            std::env::temp_dir().join(format!("xenterm-set-data-dir-file-{}", std::process::id()));
        let _ = std::fs::remove_file(&file);
        std::fs::write(&file, b"not a directory").unwrap();
        let file_c = CString::new(file.to_string_lossy().as_bytes()).unwrap();
        assert_eq!(xenterm_set_data_dir(file_c.as_ptr()), 0);
        let _ = std::fs::remove_file(&file);

        let directory =
            std::env::temp_dir().join(format!("xenterm-set-data-dir-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&directory);
        std::fs::create_dir_all(&directory).unwrap();
        let directory_c = CString::new(directory.to_string_lossy().as_bytes()).unwrap();
        assert_eq!(xenterm_set_data_dir(directory_c.as_ptr()), 1);
        // Embedders call it on every isolate; an already pinned profile is
        // success (the core treats the repeat as a no-op), not a failure.
        assert_eq!(xenterm_set_data_dir(directory_c.as_ptr()), 1);
        let _ = std::fs::remove_dir_all(&directory);
    }
}
