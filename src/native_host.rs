//! Helpers for the native host-only binary (`src/bin/host_native.rs`).
//!
//! The binary links the `taildesk` rlib directly (no Flutter), draws a tiny Win32
//! window and runs the controlled-side server in-process. When a peer is
//! authorized, the server spawns `current_exe --cm`; that child calls
//! [`run_headless_cm`] instead of opening another host window.

use crate::ui_cm_interface::{start_ipc, Client, ConnectionManager, InvokeUiCM};

#[derive(Clone)]
struct HeadlessCm;

impl InvokeUiCM for HeadlessCm {
    fn add_connection(&self, _client: &Client) {}
    fn remove_connection(&self, _id: i32, _close: bool) {}
    fn new_message(&self, _id: i32, _text: String) {}
    fn change_theme(&self, _dark: String) {}
    fn change_language(&self) {}
    fn show_elevation(&self, _show: bool) {}
    fn update_voice_call_state(&self, _client: &Client) {}
    fn file_transfer_log(&self, _action: &str, _log: &str) {}
}

/// Connection-manager role (`--cm`) without any UI. Blocks until the IPC
/// listener started by `ui_cm_interface::start_ipc` exits.
pub fn run_headless_cm() {
    let cm = ConnectionManager {
        ui_handler: HeadlessCm,
    };
    start_ipc(cm);
}

/// Current tailcat connection address (`tc...`), empty until the tunnel is up.
pub fn host_address() -> String {
    hbb_common::config::Config::get_option(crate::tailcat::OPTION_ADDR)
}

/// Last tailcat start error (already scrubbed of secrets by the caller side).
pub fn host_start_error() -> String {
    crate::tailcat::host::start_error()
}

/// Number of authorized remote-control connections.
pub fn remote_connection_count() -> usize {
    crate::AUTHED_CONNS
        .lock()
        .map(|conns| {
            conns
                .iter()
                .filter(|c| c.conn_type == crate::AuthConnType::Remote)
                .count()
        })
        .unwrap_or(0)
}

/// Headless equivalent of the controlled-side part of `start_server(true, false)`:
/// starts the main IPC listener (so CLI helpers and the spawned `--cm` child can
/// reach us), keyboard recovery, then the LAN listener + tailcat tunnel server.
/// Blocks forever. Call it on a dedicated thread with host mode already enabled.
pub fn run_host_server() {
    #[cfg(windows)]
    base::platform::windows::start_cpu_performance_monitor();
    crate::common::set_server_running(true);
    // If a different TailDesk instance already owns the main IPC pipe, this
    // simply returns an error and we keep running; no process is killed.
    if let Err(err) = std::thread::Builder::new()
        .name("taildesk-ipc".to_owned())
        .spawn(|| {
            if let Err(err) = crate::ipc::start("") {
                hbb_common::log::debug!("native host: main IPC unavailable: {err}");
            }
        })
    {
        hbb_common::log::debug!("native host: could not spawn IPC thread: {err}");
    }
    crate::server::input_service::fix_key_down_timeout_loop();
    match hbb_common::tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt.block_on(crate::RendezvousMediator::start_all()),
        Err(err) => hbb_common::log::error!("native host: tokio runtime: {err}"),
    }
}

/// Stop serving: switch tailcat host mode to control (the serve loop notices and
/// closes the tunnel), clear the published address and reap `--cm` children.
/// The caller then destroys the window and the process exits, which tears down
/// the IPC listener and every server task.
pub fn stop_host_for_exit() {
    crate::tailcat::host::set_mode("control".to_owned());
    hbb_common::config::Config::set_option(crate::tailcat::OPTION_ADDR.to_owned(), String::new());
    let children = std::mem::take(&mut *crate::server::CHILD_PROCESS.lock().unwrap());
    for mut child in children {
        let _ = child.kill();
        let _ = child.wait();
    }
    // Let the tailcat serve loop observe the mode switch and call TcStopServe.
    std::thread::sleep(std::time::Duration::from_millis(250));
}
