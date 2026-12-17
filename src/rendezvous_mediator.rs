//! The controlled side's way in. Upstream RustDesk registers with a rendezvous server here and
//! answers its punch-hole / relay requests; this build has no rendezvous or relay server at all.
//! Sessions arrive through Tailcat or the sharing-gated direct listener in `crate::lan`.

use std::sync::atomic::AtomicBool;

use hbb_common::{
    allow_err,
    config::{self, Config},
    log, sleep, tokio,
};

use crate::server::{check_zombie, new as new_server, ConnectionMeta, ServerPtr};

pub struct RendezvousMediator;

impl RendezvousMediator {
    pub async fn start_all() {
        if config::is_outgoing_only() {
            loop {
                sleep(1.).await;
            }
        }
        #[cfg(target_os = "windows")]
        if crate::platform::is_installed() && crate::is_server() {
            crate::updater::start_auto_update();
        }
        check_zombie();
        let server = new_server();
        tokio::spawn(crate::lan::serve(server.clone()));
        scrap::codec::test_av1();
        tailcat_server(server).await;
    }
}

/// Accepts RustDesk sessions arriving through the tailcat tunnel. The tunnel delivers them to a
/// loopback-only listener. The separate sharing-gated LAN listener is managed by `crate::lan`.
async fn tailcat_server(server: ServerPtr) {
    crate::tailcat::host::set_address(String::new());
    let mut retry_secs: u64 = 10;
    loop {
        while !crate::tailcat::host::enabled() {
            retry_secs = 10;
            sleep(0.1).await;
        }
        if !crate::tailcat::host::begin_start() {
            continue;
        }
        let mut served = false;
        let stopped = accept_tailcat(server.clone(), &mut served).await;
        crate::tailcat::host::set_address(String::new());
        loop {
            match tokio::task::spawn_blocking(crate::tailcat::stop_serving).await {
                Ok(Ok(())) => break,
                Ok(Err(error)) => log::error!("tailcat stop failed: {error}"),
                Err(error) => log::error!("tailcat stop task failed: {error}"),
            }
            sleep(1.).await;
        }
        crate::tailcat::host::set_running(false);
        if stopped || !crate::tailcat::host::enabled() {
            retry_secs = 10;
            continue;
        }
        // Relay failures are retried with backoff (10s, 30s, 60s, then every
        // 60s) instead of staying permanently failed. start_error is left
        // empty so the UI shows starting/reconnecting rather than "启动失败";
        // a successful serve (or a relay failover inside Go) restores the
        // online state and publishes the current address.
        if served {
            retry_secs = 10;
        }
        log::error!("Tailcat relay unavailable; retrying in {retry_secs}s");
        let mut waited_ms: u64 = 0;
        while waited_ms < retry_secs * 1000 && crate::tailcat::host::enabled() {
            sleep(0.2).await;
            waited_ms += 200;
        }
        retry_secs = match retry_secs {
            10 => 30,
            30 => 60,
            _ => 60,
        };
    }
}

async fn accept_tailcat(server: ServerPtr, served: &mut bool) -> bool {
    if !crate::tailcat::host::enabled() {
        return true;
    }
    let listener = match hbb_common::tokio::net::TcpListener::bind("127.0.0.1:0").await {
        Ok(l) => l,
        Err(err) => {
            log::error!("tailcat: loopback listen failed: {err}");
            crate::tailcat::host::log_start_failure("Local listener: unable to bind loopback port");
            return false;
        }
    };
    let port = match listener.local_addr() {
        Ok(a) => a.port(),
        Err(err) => {
            log::error!("tailcat: {err}");
            crate::tailcat::host::log_start_failure("Local listener: unable to read loopback address");
            return false;
        }
    };
    let local_token = crate::tailcat::transport::local_token();
    if !crate::tailcat::host::enabled() {
        return true;
    }
    let addr = match tokio::task::spawn_blocking(move || crate::tailcat::serve(port, &local_token)).await {
        Ok(Ok(addr)) => addr,
        Ok(Err(err)) => {
            crate::tailcat::host::log_start_failure(&err.to_string());
            log::error!("Tailcat initialization failed; retrying with relay failover");
            return false;
        }
        Err(_) => {
            crate::tailcat::host::log_start_failure("Initialization: transport task failed");
            return false;
        }
    };
    if !crate::tailcat::host::enabled() {
        return true;
    }
    crate::tailcat::host::set_address(addr.clone());
    let region = relay_region_label();
    if region.is_empty() {
        log::info!("Tailcat sharing ready");
    } else {
        log::info!("Tailcat sharing ready (relay region {region})");
    }
    *served = true;

    // The Go watchdog can rebuild the tunnel on another DERP region; its
    // address then changes and must be republished to the config option the
    // host page and short-ID claim read.
    let watcher = tokio::spawn(async move {
        let mut published = addr;
        loop {
            sleep(2.).await;
            if !crate::tailcat::host::enabled() {
                return;
            }
            let current = match tokio::task::spawn_blocking(crate::tailcat::serve_addr).await {
                Ok(current) => current,
                Err(error) => {
                    log::debug!("tailcat address watcher task: {error}");
                    continue;
                }
            };
            if !current.is_empty() && current != published {
                let region = relay_region_label();
                if region.is_empty() {
                    log::info!("Tailcat relay switched; publishing updated address");
                } else {
                    log::info!("Tailcat relay switched; publishing updated address (relay region {region})");
                }
                published = current.clone();
                crate::tailcat::host::set_address(current);
            }
        }
    });
    let handshakes = std::sync::Arc::new(tokio::sync::Semaphore::new(64));
    loop {
        if !crate::tailcat::host::enabled() {
            watcher.abort();
            return true;
        }
        let accepted = tokio::select! {
            accepted = listener.accept() => accepted,
            _ = sleep(0.1) => continue,
        };
        let (mut stream, _) = match accepted {
            Ok(x) => x,
            Err(err) => {
                log::error!("tailcat accept: {err}");
                sleep(0.1).await;
                continue;
            }
        };
        let Ok(permit) = handshakes.clone().try_acquire_owned() else {
            continue;
        };
        let local_addr = stream
            .local_addr()
            .unwrap_or(Config::get_any_listen_addr(true));
        let server = server.clone();
        tokio::spawn(async move {
            let addr = match crate::tailcat::transport::authenticate_local(&mut stream, &local_token)
                .await
            {
                Ok(addr) => addr,
                Err(_) => return,
            };
            if !crate::tailcat::host::enabled() {
                return;
            }
            drop(permit);
            if let Err(err) = stream.set_nodelay(true) {
                log::trace!("tailcat local socket: {err}");
                return;
            }
            allow_err!(
                crate::server::create_tcp_connection(
                    server,
                    hbb_common::Stream::from(stream, local_addr),
                    addr,
                    false,
                    ConnectionMeta {
                        via_tailcat: true,
                        ..Default::default()
                    },
                )
                .await
            );
        });
    }
}

/// Relay region label from the live Go status JSON, for diagnostic logs.
fn relay_region_label() -> String {
    let status = crate::tailcat::serve_status();
    let Ok(value) = serde_json::from_str::<serde_json::Value>(&status) else {
        return String::new();
    };
    let code = value
        .get("region_code")
        .and_then(|item| item.as_str())
        .unwrap_or("")
        .trim();
    let id = value
        .get("home_region")
        .and_then(|item| item.as_i64())
        .unwrap_or(0);
    match (code.is_empty(), id == 0) {
        (false, false) => format!("{code}, id {id}"),
        (false, true) => code.to_owned(),
        (true, false) => format!("id {id}"),
        (true, true) => String::new(),
    }
}
