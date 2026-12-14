//! The xenterm service core, as a library.
//!
//! The binary in `main.rs` is a thin entry (CLI / MCP / help); everything the
//! product does lives here so the Flutter frontend's bridge crate
//! (`apps/xenterm/native`, docs/flutter-bridge.md) can link the core
//! in-process. The layering rules in `arch_guards` hold for any consumer: no
//! module in this library names a UI toolkit, and the `dead_code` allows
//! below mark the bridge surface waiting for the frontend's callers — remove
//! them module by module as the bridge grows real ones.

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[allow(dead_code)]
pub mod app;

#[allow(dead_code)]
pub mod automation;
#[allow(dead_code)]
pub mod cli;

#[allow(dead_code)]
pub mod config;

/// Public façade for in-process frontends (the Flutter bridge).
pub mod frontend;

#[allow(dead_code)]
pub mod core;

#[allow(dead_code)]
pub mod i18n;

#[allow(dead_code)]
pub mod logging;

#[allow(dead_code)]
pub mod mcp;

#[allow(dead_code)]
pub mod resource;

#[allow(dead_code)]
pub mod session;

#[allow(dead_code)]
pub mod sftp;

#[allow(dead_code)]
pub mod ssh;

#[allow(dead_code)]
pub mod terminal;
pub mod update;

#[allow(dead_code)]
pub mod tunnel;

#[allow(dead_code)]
pub mod version;

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[allow(dead_code)]
pub mod webdav;

#[allow(dead_code)]
pub mod wallpaper;

#[cfg(test)]
mod arch_guards;

/// Runs one manual WebDAV sync against the configured server and returns the
/// status line for the UI.
///
/// `upload = true` pushes the current configuration, `false` fetches and
/// imports it. The network request runs without the store lock held so the UI
/// keeps reading settings while the server is slow; the returned status line
/// may save the imported sessions.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn webdav_sync(
    store: &std::sync::Mutex<crate::config::ConfigStore>,
    upload: bool,
) -> Result<String, String> {
    let task = {
        let store = store
            .lock()
            .map_err(|_| "configuration store is unavailable".to_string())?;
        crate::app::webdav::WebdavSync::prepare(&store, upload)?
    };
    let run = task.run();
    let mut store = store
        .lock()
        .map_err(|_| "configuration store is unavailable".to_string())?;
    run.status_line(&mut store)
}
