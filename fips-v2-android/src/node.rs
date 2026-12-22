//! A FIPS node on its own thread and runtime: `start` must run inside a
//! runtime, and the rx loop then owns the node until it is told to stop.

use std::net::Ipv6Addr;
use std::time::Duration;

use anyhow::{Context, Result};
use fips::{Config, Identity, Node};

/// FIPS's per-peer connected UDP socket stops rx on a Mac about a second
/// after the handshake (seen 2026-10-13). Our old fork kept it off on macOS
/// by default; fips master turns it on unless FIPS_MACOS_CONNECTED_UDP or
/// FIPS_CONNECTED_UDP says otherwise. Keep it off unless one is set, so a
/// tester can still try it with FIPS_MACOS_CONNECTED_UDP=1. iOS and Android
/// never read the flag. Runs once, before the first node in the process
/// starts: every later spawn waits on the `Once`, so no fips thread is
/// reading the environment while it is written.
fn keep_mac_connected_udp_off() {
    #[cfg(target_os = "macos")]
    {
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| {
            if std::env::var_os("FIPS_MACOS_CONNECTED_UDP").is_none()
                && std::env::var_os("FIPS_CONNECTED_UDP").is_none()
            {
                // SAFETY: see above; no node has started in this process yet.
                unsafe { std::env::set_var("FIPS_MACOS_CONNECTED_UDP", "0") };
            }
        });
    }
}

/// The node's in-process control line (patch B's `EmbeddedControl`) with the
/// runtime that drives it, so threads outside the runtime can ask it.
#[derive(Clone)]
pub(crate) struct NodeControl {
    inner: fips::control::EmbeddedControl,
    rt: tokio::runtime::Handle,
}

impl NodeControl {
    /// Answer `command`, waiting at most `timeout`. Reads (`show_*`) come from
    /// the node's snapshots off its loop; everything else is answered on the
    /// loop. The data on "ok".
    pub(crate) fn request(
        &self,
        command: &str,
        params: serde_json::Value,
        timeout: Duration,
    ) -> Result<Option<serde_json::Value>> {
        let ask = async {
            tokio::time::timeout(timeout, self.inner.request(command, Some(params))).await
        };
        // Handle::block_on panics inside a runtime; ask from a scoped thread there.
        let answer = if tokio::runtime::Handle::try_current().is_ok() {
            std::thread::scope(|s| s.spawn(|| self.rt.block_on(ask)).join())
                .map_err(|_| anyhow::anyhow!("control request panicked"))?
        } else {
            self.rt.block_on(ask)
        };
        let response = answer.map_err(|_| anyhow::anyhow!("node did not answer in {timeout:?}"))?;
        anyhow::ensure!(response.status == "ok", "{}", response.message.unwrap_or_default());
        Ok(response.data)
    }
}

/// Whether the node still has to be stopped once its rx loop returns. The
/// loop's shutdown drain stops it itself; any other end (an error) leaves it
/// running. Stop twice is safe either way.
fn needs_stop(state: fips::NodeState) -> bool {
    state.can_stop()
}

pub(crate) struct Spawned {
    pub npub: String,
    pub address: Ipv6Addr,
    pub mtu: usize,
    pub tun: (fips::ipv6tun::tun::TunOutboundTx, std::sync::mpsc::Receiver<Vec<u8>>),
    pub control: NodeControl,
    pub stop: tokio::sync::oneshot::Sender<()>,
    pub thread: std::thread::JoinHandle<()>,
}

/// Start a node that runs as `identity`. The key is never in `config`: the
/// engine has no config key for it any more, and a config that named one
/// would start under a fresh key every time (unpairing every device), so the
/// running npub is checked against `identity`'s before this returns.
pub(crate) fn spawn(identity: Identity, config: Config, name: &str) -> Result<Spawned> {
    let expected = identity.npub();
    keep_mac_connected_udp_off();
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
    let thread = std::thread::Builder::new()
        .name(name.into())
        .spawn(move || {
            let rt = match tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
            {
                Ok(rt) => rt,
                Err(e) => {
                    let _ = ready_tx.send(Err(anyhow::anyhow!("runtime: {e}")));
                    return;
                }
            };
            rt.block_on(async move {
                // BLE only when this engine's config carries a ble transport.
                #[cfg(target_os = "android")]
                let ble_wanted = !config.transports.ble.is_empty();
                let mut node = match Node::with_identity(identity, config) {
                    Ok(n) => n,
                    Err(e) => {
                        let _ = ready_tx.send(Err(anyhow::anyhow!("Node::with_identity: {e}")));
                        return;
                    }
                };
                let tun = node.enable_app_owned_tun();
                // The app's Bluetooth radio, if any, goes into this engine's slot (nearby BLE lane).
                // With BLE off there is no slot, and a slot left from an older engine is dropped:
                // no bridge would accept an inbound channel that no transport drains.
                #[cfg(target_os = "android")]
                let ble_slot = ble_wanted.then(|| node.enable_app_owned_ble_radio());
                #[cfg(target_os = "android")]
                crate::nearby::ble_radio::arm(ble_slot.clone());
                let control = NodeControl {
                    inner: node.enable_embedded_control(),
                    rt: tokio::runtime::Handle::current(),
                };
                let npub = node.npub();
                let address = node.identity().address().to_ipv6();
                let mtu = node.effective_ipv6_mtu() as usize;
                if let Err(e) = node.start().await {
                    let _ = ready_tx.send(Err(anyhow::anyhow!("start: {e}")));
                    return;
                }
                let _ = ready_tx.send(Ok((npub, address, mtu, tun, control)));
                if let Err(e) = node
                    .run_rx_loop_with_shutdown(async {
                        let _ = stop_rx.await;
                    })
                    .await
                {
                    tracing::warn!("fips rx loop ended: {e}");
                }
                // A shutdown drain already stops the node: stopping it again
                // only logged "fips stop: node not started" on every restart.
                if needs_stop(node.state()) {
                    if let Err(e) = node.stop().await {
                        tracing::warn!("fips stop: {e}");
                    }
                }
                // The stopped engine's bridge goes too, so the app's radio has nothing to feed.
                #[cfg(target_os = "android")]
                if let Some(slot) = &ble_slot {
                    crate::nearby::ble_radio::disarm(slot);
                }
            });
        })?;

    let (npub, address, mtu, tun, control) =
        ready_rx.recv_timeout(Duration::from_secs(30)).context("node did not report ready")??;
    if npub != expected {
        let _ = stop_tx.send(());
        let _ = thread.join();
        anyhow::bail!("mesh key changed: started as {npub}, expected {expected}");
    }
    Ok(Spawned { npub, address, mtu, tun, control, stop: stop_tx, thread })
}

#[cfg(test)]
mod tests {
    use super::needs_stop;
    use fips::NodeState;

    #[test]
    fn only_a_running_node_is_stopped_again() {
        assert!(needs_stop(NodeState::Running));
        assert!(needs_stop(NodeState::Degraded));
        assert!(!needs_stop(NodeState::Stopped), "the drain stopped it");
        assert!(!needs_stop(NodeState::Stopping));
        assert!(!needs_stop(NodeState::Created));
    }
}
