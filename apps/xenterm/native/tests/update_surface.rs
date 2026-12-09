//! The update download/install FFI surface without a network check.
//!
//! A real check talks to GitHub, so these tests cover the safe off-line paths:
//! the status snapshot starts idle, a download without a checked plan refuses
//! without fetching anything, and an install without a ready package fails with
//! a user-facing error. The asset selection and hash logic are unit-tested in
//! `crates/xenterm/src/update.rs`.

use std::ffi::CStr;

fn take(ptr: *mut std::ffi::c_char) -> String {
    assert!(!ptr.is_null(), "bridge returned null");
    let text = unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    xenterm_bridge::xenterm_string_free(ptr);
    text
}

fn json(ptr: *mut std::ffi::c_char) -> serde_json::Value {
    serde_json::from_str(&take(ptr)).unwrap()
}

#[test]
fn update_download_surface_refuses_without_a_checked_plan() {
    let idle = json(xenterm_bridge::xenterm_update_download_status());
    assert_eq!(idle["state"], "idle");
    assert_eq!(idle["received"], 0);
    assert!(idle["path"].is_null());
    assert!(idle["error"].is_null());

    // The entry point takes no URL: with no plan from a check it must refuse
    // rather than download anything.
    assert_eq!(xenterm_bridge::xenterm_update_download_start(), 0);
    let failed = json(xenterm_bridge::xenterm_update_download_status());
    assert_eq!(failed["state"], "failed");
    assert!(
        failed["error"]
            .as_str()
            .is_some_and(|error| !error.is_empty()),
        "a refused download explains itself: {failed}"
    );

    // Installing without a ready download fails with a user-facing message.
    let install = json(xenterm_bridge::xenterm_update_install());
    assert_eq!(install["ok"], false);
    assert!(
        install["error"]
            .as_str()
            .is_some_and(|error| !error.is_empty()),
        "a missing package explains itself: {install}"
    );
}
