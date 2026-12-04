//! A FIPS node on its own thread and runtime: `start` must run inside a
//! runtime, and the rx loop then owns the node until it is told to stop.

use std::net::Ipv6Addr;
use std::time::Duration;

use anyhow::{Context, Result};
use fips::{Config, Identity, Node};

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
                let mut node = match Node::with_identity(identity, config) {
                    Ok(n) => n,
                    Err(e) => {
                        let _ = ready_tx.send(Err(anyhow::anyhow!("Node::with_identity: {e}")));
                        return;
                    }
                };
                let tun = node.enable_app_owned_tun();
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
                if let Err(e) = node.stop().await {
                    tracing::warn!("fips stop: {e}");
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
