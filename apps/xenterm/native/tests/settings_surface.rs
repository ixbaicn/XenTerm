//! Desktop settings surface: mouse forwarding (new), download prompt (new) and
//! the MCP permission gates that the Settings > MCP & permissions page writes.

use std::ffi::{CStr, CString};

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

fn apply(values: serde_json::Value) {
    let payload = CString::new(values.to_string()).unwrap();
    let result = json(xenterm_bridge::xenterm_settings_set(payload.as_ptr()));
    assert_eq!(
        result["ok"],
        true,
        "settings write failed: {}",
        result["error"].as_str().unwrap_or("")
    );
}

fn read() -> serde_json::Value {
    json(xenterm_bridge::xenterm_settings_json())
}

#[test]
fn desktop_settings_round_trip_includes_mcp_mouse_and_download() {
    let dir = std::env::temp_dir().join(format!(
        "xenterm-bridge-settings-surface-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    std::env::set_var("XENTERM_DATA_DIR", &dir);
    let mut args = vec!["xenterm-bridge-test".to_string()];
    xenterm::config::configure_profile(&mut args).unwrap();

    // New/legacy config defaults: mouse forwarding is on, download prompting
    // and MCP capabilities are off.
    let initial = read();
    assert_eq!(initial["mouse_tracking"], true);
    assert_eq!(initial["download_always_ask"], false);
    assert_eq!(initial["mcp_enabled"], false);
    assert_eq!(initial["mcp_access_mode"], "restricted");
    assert_eq!(initial["mcp_use_saved_credentials"], false);
    assert_eq!(initial["mcp_execution_log_retention_days"], 7);
    assert_eq!(initial["hide_cmd_bar"], false);
    assert_eq!(initial["update_check_enabled"], true);
    assert_eq!(initial["webdav_enabled"], false);
    assert_eq!(initial["webdav_has_password"], false);

    apply(serde_json::json!({
        "mouse_tracking": false,
        "download_always_ask": true,
        "mcp_enabled": true,
        "mcp_access_mode": "restricted",
        "mcp_use_saved_credentials": true,
        "mcp_allow_commands": true,
        "mcp_allow_file_transfers": false,
        "mcp_execution_log_enabled": true,
        "mcp_execution_log_retention_days": 30,
        "hide_cmd_bar": true,
        "update_check_enabled": false,
        "webdav_enabled": true,
        "webdav_url": "https://dav.example.com/base/",
        "webdav_username": "me",
        "webdav_password": "test-password",
        "webdav_remote_path": "/xenterm/connections.json",
        "webdav_accept_invalid_certs": true,
    }));
    let stored = read();
    assert_eq!(stored["mouse_tracking"], false);
    assert_eq!(stored["download_always_ask"], true);
    assert_eq!(stored["mcp_enabled"], true);
    assert_eq!(stored["mcp_access_mode"], "restricted");
    assert_eq!(stored["mcp_use_saved_credentials"], true);
    assert_eq!(stored["mcp_allow_commands"], true);
    assert_eq!(stored["mcp_allow_file_transfers"], false);
    assert_eq!(stored["mcp_execution_log_enabled"], true);
    assert_eq!(stored["mcp_execution_log_retention_days"], 30);
    assert_eq!(stored["hide_cmd_bar"], true);
    assert_eq!(stored["update_check_enabled"], false);
    assert_eq!(stored["webdav_enabled"], true);
    assert_eq!(stored["webdav_url"], "https://dav.example.com/base");
    assert_eq!(stored["webdav_username"], "me");
    assert_eq!(stored["webdav_remote_path"], "xenterm/connections.json");
    assert_eq!(stored["webdav_accept_invalid_certs"], true);
    assert_eq!(stored["webdav_has_password"], true);

    // Command-bar history is persisted through the same profile.
    for command in ["ls -la", "git status"] {
        let payload = CString::new(serde_json::json!({"command": command}).to_string()).unwrap();
        assert_eq!(
            xenterm_bridge::xenterm_command_history_push(payload.as_ptr()),
            1
        );
    }
    let history = json(xenterm_bridge::xenterm_command_history_json());
    assert_eq!(history, serde_json::json!(["ls -la", "git status"]));
    assert_eq!(xenterm_bridge::xenterm_command_history_clear(), 1);
    assert_eq!(
        json(xenterm_bridge::xenterm_command_history_json()),
        serde_json::json!([])
    );

    // Full access grants every capability without discarding the restricted
    // preferences the user already recorded.
    apply(serde_json::json!({"mcp_access_mode": "full"}));
    let full = read();
    assert_eq!(full["mcp_access_mode"], "full");
    assert_eq!(full["mcp_use_saved_credentials"], true);
    assert_eq!(full["mcp_allow_commands"], true);
    assert_eq!(full["mcp_allow_file_transfers"], true);

    // Retention is clamped to the documented 1..=365 range.
    apply(serde_json::json!({"mcp_execution_log_retention_days": 1000}));
    assert_eq!(read()["mcp_execution_log_retention_days"], 365);

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn mouse_reports_without_a_live_session_are_ignored() {
    let payload = CString::new(r#"{"kind":"press","button":0,"col":0,"row":0}"#).unwrap();
    assert_eq!(
        xenterm_bridge::xenterm_session_mouse(u64::MAX, payload.as_ptr()),
        0
    );
}
