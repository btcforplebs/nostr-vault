//! libnvfips: the FIPS mesh for the Nostr Vault Android app.
//!
//! Upstream FIPS runs in-process with an app-owned TUN, so the app needs no
//! VpnService and does not take the phone's one VPN slot. Mesh IPv6 packets
//! are terminated by fips-v2's userspace TCP/IP stack, which splices each mesh
//! connection to an ordinary localhost socket (the relay, or a local listener).
//!
//! The Kotlin side is `com.nostrvault.fips.FipsBridge`. Control plane only:
//! no packet ever crosses JNI.

// The probe's single-mode `run` and `Mode` go unused here.
#[allow(dead_code)]
#[path = "../../fips-v2/src/stack.rs"]
mod stack;

mod node;
mod lan_addrs;
pub mod nearby;
pub mod own_devices;
pub mod relay_link;
pub mod strangers;
mod sessions;
pub mod udp_port;
pub use udp_port::BOX_UDP_PORT;
#[cfg(test)]
mod reserve_tests;
pub use relay_link::relay_push;

use std::net::{Ipv6Addr, SocketAddr};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use fips::Identity;
use fips::fips_core::identity::{PeerIdentity, decode_nsec, encode_nsec};
use fips::Config;
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

/// The one mesh port a vault serves on. `stack.rs` reads it from the crate root.
pub const MESH_PORT: u16 = 80;

/// What the app passes to `start`, as JSON. Every field is optional.
#[derive(Deserialize, Default, Clone)]
#[serde(default)]
pub struct StartOptions {
    /// Npubs dialed at start. Anyone can reach this device; `ingress` adds
    /// any other npub on demand.
    pub peers: Vec<String>,
    /// Advert and signaling relays. Empty keeps upstream's defaults.
    pub relays: Vec<String>,
    /// Local UDP port; 0 lets the OS choose. A taken port falls back to 0
    /// ([`udp_port::fallback`]).
    pub udp_port: u16,
    /// With a non-zero `udp_port`: a port still taken after the retries fails
    /// `start` instead of falling back to random. For a box whose firewall
    /// opens exactly this port (nix `openFirewall`).
    pub udp_port_strict: bool,
    /// Offer private LAN addresses to peers (same-network testing only).
    pub lan: bool,
    /// With `lan`: offer these addresses instead of this machine's interfaces.
    /// For a box in a container behind a bridge (StartOS), whose interfaces
    /// carry only the bridge address: the host's LAN address goes here.
    /// Every entry must be an IP address; empty reads the interfaces.
    pub lan_addrs: Vec<String>,
    /// Stop sharing once this many bytes have gone to the mesh since sharing
    /// was turned on. 0 keeps the default; there is no "unlimited".
    pub max_serve_bytes: u64,
    /// Also peer with the public seeds in [`relay_link::PUBLIC_SEEDS`]: the
    /// route a browser relay page is on. Each seed learns this device's public
    /// IP, as any server it connects to does; nothing is advertised.
    pub public_seeds: bool,
    /// Path for the node's datagram API socket, inside the app's sandbox.
    /// Empty leaves it off, and with it `relay_push`.
    pub relay_socket: String,
    /// The owner's devices. Set, only they reach this node: see
    /// [`own_devices`]. Empty leaves the node open to anyone, as before.
    pub own_devices: Vec<String>,
    /// With `own_devices`: everyone else may reach this loopback port while
    /// sharing, capped ([`strangers`]). It is Haven's mesh door
    /// (`HAVEN_MESH_PLAIN_PORT`), never the relay port own devices get: the
    /// door is the policy layer for mesh visitors. They find this node
    /// through `public_seeds`. 0: they get silence.
    pub strangers_port: u16,
    /// Read anyone's vault without giving it this node's address: offers
    /// are answered for `own_devices` only (for nobody when it is empty), and
    /// `ingress` to an npub outside it sends no traversal offer. The vault is
    /// reached over the mesh through the public seeds, on the strangers'
    /// capped stack, never the owner's. Without `public_seeds` such a vault
    /// is out of reach (the read fails, the app falls back to the URL), but
    /// offers still go unanswered: the engine is never open. For a phone that
    /// reads its follows' photos (client engine).
    pub read_anyone: bool,
    /// Post no public ad (kind 37195). For a phone with no paired device:
    /// paired ones find it by the ad, and nobody else needs it. The ad
    /// relays are still read, so the node can dial peers by theirs. False
    /// (the default) posts it, as before.
    pub no_advert: bool,
}

/// What sharing gives the mesh before it stops, unless the app sets its own.
const DEFAULT_SERVE_TOTAL: u64 = 1 << 30;
/// One visitor's share of that, so one reader cannot use it all.
const SERVE_PER_PEER: u64 = 256 << 20;
/// Parallel loads from one visitor (a gallery opens several at once).
const SERVE_PER_PEER_OPEN: usize = 6;

fn serve_limits(opts: &StartOptions) -> stack::ServeLimits {
    // Own-devices mode serves no visitors: the owner's full-history copy
    // runs uncapped, as it did through the fipsv2-probe helper.
    if !opts.own_devices.is_empty() {
        return stack::ServeLimits::default();
    }
    let total = if opts.max_serve_bytes == 0 { DEFAULT_SERVE_TOTAL } else { opts.max_serve_bytes };
    stack::ServeLimits {
        total_bytes: total,
        per_peer_bytes: SERVE_PER_PEER.min(total),
        per_peer_open: SERVE_PER_PEER_OPEN,
    }
}

#[derive(Serialize)]
struct Status {
    running: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    npub: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    address: Option<String>,
    uptime_s: u64,
    exported: Vec<u16>,
    peers: Vec<String>,
    /// Npubs with an established end-to-end session, direct or through
    /// another node (a public seed). One here and not in `peers` is reached
    /// only through the seed.
    sessions: Vec<String>,
    /// Friends' vaults open for reading, each on a loopback port.
    reading: Vec<Reading>,
    counters: CountersOut,
    /// Sharing was turned off because the mesh pulled `max_serve_bytes`.
    cap_reached: bool,
    max_serve_bytes: u64,
    /// `relay_push` can run: the datagram API socket is on.
    relay_link: bool,
    /// Own-devices mode with `strangers` on.
    #[serde(skip_serializing_if = "Option::is_none")]
    strangers: Option<StrangersOut>,
}

#[derive(Serialize)]
struct StrangersOut {
    open: usize,
    total: u64,
    refused: u64,
    rx: u64,
    tx: u64,
}

#[derive(Serialize)]
struct Reading {
    npub: String,
    port: u16,
    /// The mesh port it reaches.
    #[serde(skip)]
    to: u16,
    /// Read over the strangers' stack, without a dial (read_anyone).
    #[serde(skip)]
    via_mesh: bool,
}

/// Served = friends reading this phone's relay; read = this phone reading
/// theirs. `_rx` is bytes from the mesh, `_tx` bytes sent to it.
#[derive(Serialize, Default)]
struct CountersOut {
    served_open: u64,
    served_total: u64,
    served_rx: u64,
    served_tx: u64,
    read_open: u64,
    read_total: u64,
    read_rx: u64,
    read_tx: u64,
    served_refused: u64,
}

impl CountersOut {
    fn from(c: &stack::Counters) -> Self {
        let get = |a: &std::sync::atomic::AtomicU64| a.load(Ordering::Relaxed);
        Self {
            served_open: get(&c.served_open),
            served_total: get(&c.served_total),
            served_rx: get(&c.served_rx),
            served_tx: get(&c.served_tx),
            read_open: get(&c.read_open),
            read_total: get(&c.read_total),
            read_rx: get(&c.read_rx),
            read_tx: get(&c.read_tx),
            served_refused: get(&c.served_refused),
        }
    }
}

struct Running {
    npub: String,
    address: Ipv6Addr,
    started: Instant,
    /// The port being shared on the mesh; `None` while sharing is off.
    exported: Option<u16>,
    reading: Vec<Reading>,
    ctl: Arc<stack::Control>,
    /// Commands into the node's rx loop (adding a peer at runtime).
    control: crate::node::NodeControl,
    stack_thread: std::thread::JoinHandle<()>,
    /// The datagram API socket `relay_push` connects through; `None` when off.
    relay_socket: Option<std::path::PathBuf>,
    /// Set in own-devices mode: the only npubs `ingress` dials.
    own: Option<own_devices::OwnDevices>,
    strangers: Option<strangers::Strangers>,
    /// Where strangers go while sharing (`StartOptions::strangers_port`).
    strangers_port: u16,
    /// `StartOptions::read_anyone`.
    read_anyone: bool,
    stop: tokio::sync::oneshot::Sender<()>,
    node_thread: std::thread::JoinHandle<()>,
    /// The node's peers as last read by `peer_watch`; status reads this.
    peers: Arc<std::sync::Mutex<Vec<String>>>,
    /// Established sessions as last read by `peer_watch`.
    sessions: Arc<std::sync::Mutex<Vec<String>>>,
    peer_watch: Option<PeerWatch>,
}

/// Reads the node's peers every [`PEER_WATCH_EVERY`] on its own thread, so
/// `status_json` (polled on the iOS and Mac main thread) never waits on the
/// node's loop.
struct PeerWatch {
    stop: Arc<std::sync::atomic::AtomicBool>,
    thread: std::thread::JoinHandle<()>,
}

const PEER_WATCH_EVERY: Duration = Duration::from_secs(2);

impl PeerWatch {
    fn start(
        control: crate::node::NodeControl,
        peers: Arc<std::sync::Mutex<Vec<String>>>,
        sessions: Arc<std::sync::Mutex<Vec<String>>>,
    ) -> Option<Self> {
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flag = stop.clone();
        let thread = std::thread::Builder::new()
            .name("fips-peers".into())
            .spawn(move || {
                while !flag.load(Ordering::Relaxed) {
                    // A missed read keeps the last list: a busy node is not
                    // every device gone.
                    match mesh_peers(&control) {
                        Ok(now) => *peers.lock().unwrap_or_else(|e| e.into_inner()) = now,
                        Err(e) => tracing::debug!("mesh peers unread: {e:#}"),
                    }
                    if let Ok(now) = sessions::mesh_sessions(&control) {
                        *sessions.lock().unwrap_or_else(|e| e.into_inner()) = now;
                    }
                    let end = Instant::now() + PEER_WATCH_EVERY;
                    while Instant::now() < end && !flag.load(Ordering::Relaxed) {
                        std::thread::sleep(Duration::from_millis(100));
                    }
                }
            })
            .map_err(|e| tracing::warn!("no peer watch, status peers stay empty: {e}"))
            .ok()?;
        Some(Self { stop, thread })
    }

    fn stop(self) {
        self.stop.store(true, Ordering::Relaxed);
        let _ = self.thread.join();
    }
}

impl Running {
    /// A total cap turned sharing off: the owner's stack's (an open node) or
    /// the strangers' (own-devices mode, where own devices have none).
    fn cap_reached(&self) -> bool {
        self.ctl.cap_reached() || self.strangers.as_ref().is_some_and(|s| s.ctl.cap_reached())
    }

    /// The session total in force, 0 for none: in own-devices mode it binds
    /// strangers only.
    fn serve_total(&self) -> u64 {
        match &self.strangers {
            Some(s) => s.ctl.limits().total_bytes,
            None => self.ctl.limits().total_bytes,
        }
    }
}

static STATE: Mutex<Option<Running>> = Mutex::new(None);

/// The state, even after a panic while it was held: a poisoned lock would
/// otherwise fail every later call as a start error, forever.
fn state() -> std::sync::MutexGuard<'static, Option<Running>> {
    STATE.lock().unwrap_or_else(|e| e.into_inner())
}

pub const ERR_CONFIG: i32 = -1;
pub const ERR_UNSUPPORTED: i32 = -2;
pub const ERR_NOT_RUNNING: i32 = -3;
pub const ERR_ALREADY_EXPORTED: i32 = -4;
pub const ERR_START: i32 = -5;
pub const ERR_BAD_NPUB: i32 = -6;
/// `relay_push` without a datagram API socket (`relay_socket` was empty).
pub const ERR_RELAY_OFF: i32 = -7;
/// `relay_push` was handed something that is not a list of signed events.
pub const ERR_BAD_EVENTS: i32 = -8;
/// `ingress` to an npub outside `own_devices`: the dial would send this
/// node's address to it.
pub const ERR_NOT_OWN: i32 = -9;
/// `ingress` over the mesh while this node has no tree parent (it is its own
/// root): no route to anyone it is not peered with, so the read would only
/// time out. Ask again once the mesh is up.
pub const ERR_NO_TREE: i32 = -10;

/// Inbound filter FPR cap (`node.bloom.max_inbound_fpr`). The engine default,
/// 0.20 (fill ~0.725, ~2,100 entries on the fixed 1 KB filter), is below the
/// public seeds' own filter now: theirs arrives at fpr ~0.21 (fill 0.735) and
/// was refused every time (429 times in one 2026-11-08 run), so a stranger's
/// npub was never in any filter and never looked up. 0.30 is fill ~0.786,
/// ~2,500 entries. A saturated, poisoned filter (fpr near 1) is still refused.
const MAX_INBOUND_FPR: f64 = 0.30;

/// The UDP transport MTU the app pins. Upstream's default rose to 1357 (a
/// full 1280-byte IPv6 packet inside FIPS), which needs a 1385-byte IPv4
/// underlay; a phone on a narrower carrier path loses those datagrams. 1280
/// is the size NV sent before 12-04, at the cost of a mesh IPv6 MTU below
/// 1280 (fine: the app's own smoltcp stack uses the mesh MTU as is).
///
/// Outbound only: path MTU folds in each sender's own link MTU, so a peer on
/// upstream's 1357 default (seeds, droplets) still sends 1357-byte frames to
/// the phone. The phone's receive buffer takes them; a narrow carrier path
/// on the way in can still drop them.
///
/// iOS and the Mac use 1357, as FIPS Node does: at 1280 the engine warns
/// "Transport MTU too small" and fragments 1204-1280 byte packets (Logen
/// "yes all 4", 2026-12-18, Tron's LogePhone run bug 4). This is every
/// Apple engine, not only one waiting for FIPS Node: an iPhone without
/// FIPS Node runs at 1357 all the time. fips does not probe the underlay,
/// so a path narrower than 1385 (IPv4) or 1405 (IPv6) bytes drops
/// full-size frames; seeds and droplets already send 1357 to phones.
/// Android keeps 1280.
#[cfg(target_vendor = "apple")]
const UDP_MTU: u16 = 1357;
#[cfg(not(target_vendor = "apple"))]
const UDP_MTU: u16 = 1280;

/// Every caller string is decoded or quoted before it reaches the template:
/// npubs are re-encoded from their decoded keys, and relay URLs are JSON
/// strings (valid YAML), so no input can add keys or peers.
///
/// The node's key is not in it: the engine reads no key from its config (a
/// `node.identity.nsec` would be ignored and the node would start under a
/// fresh key), so [`start`] hands it to `Node::with_identity` instead.
///
/// Answering Nostr traversal offers: under `policy: configured_only` the
/// engine answers offers only from the configured peers that use Nostr
/// traversal, which here are the dialed npubs (own devices and
/// `StartOptions::peers`). The public seeds are configured with fixed
/// addresses, so they are not answered by offer.
fn config_yaml(opts: &StartOptions) -> Result<Zeroizing<String>> {
    let lan_ips = lan_addrs::candidates_yaml(&opts.lan_addrs, opts.lan)?;
    let relays = if opts.relays.is_empty() {
        String::new()
    } else {
        let list: Vec<String> = opts.relays.iter().map(|r| serde_json::Value::from(r.as_str()).to_string()).collect();
        format!("      advert_relays: [{0}]\n      dm_relays: [{0}]\n", list.join(", "))
    };
    let own = own_devices::OwnDevices::parse_for(&opts.own_devices, opts.read_anyone)?;
    // An open node already serves everyone.
    anyhow::ensure!(opts.strangers_port == 0 || own.is_some(), "strangers_port needs own_devices");
    // Strangers can fill the session table (1024 entries, free keys): own
    // devices keep a slot past it (attack review 2026-11-12, item 2).
    let limits = own.as_ref().map(|o| o.reserved_yaml()).unwrap_or_default();
    let mut dialed: Vec<String> = Vec::new();
    for npub in opts.peers.iter().chain(own.iter().flat_map(|o| o.npubs.iter())) {
        // A peer typed by hand into the config must not stop the engine.
        let npub = match PeerIdentity::from_npub(npub) {
            Ok(id) => id.npub(),
            Err(e) => {
                tracing::warn!("skipping peer {npub:?}: {e:#}");
                continue;
            }
        };
        if !dialed.contains(&npub) {
            dialed.push(npub);
        }
    }
    let mut peers = String::new();
    for npub in &dialed {
        let npub = PeerIdentity::from_npub(npub).with_context(|| format!("peer {npub:?}"))?.npub();
        peers.push_str(&format!(
            "  - npub: \"{npub}\"\n    addresses:\n      - transport: udp\n        addr: \"nat\"\n    via_nostr: true\n    connect_policy: auto_connect\n"
        ));
    }
    if opts.public_seeds {
        for seed in relay_link::PUBLIC_SEEDS {
            peers.push_str(&relay_link::seed_yaml(seed)?);
        }
    }
    let peers = if peers.is_empty() { "peers: []\n".to_string() } else { format!("peers:\n{peers}") };
    let native_api = relay_link::native_api_yaml(&opts.relay_socket)?;
    // The control socket binds under /tmp, which an app sandbox cannot write.
    Ok(Zeroizing::new(format!(
        r#"node:
  leaf_only: true
{limits}  control:
    enabled: false
  bloom:
    max_inbound_fpr: {MAX_INBOUND_FPR}
{native_api}  rendezvous:
    nostr:
      enabled: true
      advertise: {advertise}
      policy: configured_only
      share_local_candidates: {lan}
{lan_ips}{relays}dns:
  enabled: false
transports:
  udp:
    bind_addr: "0.0.0.0:{port}"
    advertise_on_nostr: {advertise}
    public: false
    mtu: {UDP_MTU}
{ble}{peers}"#,
        advertise = !opts.no_advert,
        lan = opts.lan, ble = nearby::ble_radio::yaml(),
        lan_ips = lan_ips,
        port = opts.udp_port,
        native_api = native_api,
        limits = limits,
    )))
}

pub fn generate_nsec() -> String {
    encode_nsec(&Identity::generate().keypair().secret_key())
}

/// Parse and validate the generated config. Parsing alone accepts a malformed
/// `reserved_npubs` or peer npub entry and the node then drops it,
/// which would refuse the owner's own device with no error.
fn mesh_config(yaml: &str) -> Result<Config> {
    let config: Config = serde_yaml::from_str(yaml).context("mesh config")?;
    config.validate().context("mesh config")?;
    Ok(config)
}

/// Start the node. Idempotent: an already-running node returns Ok.
pub fn start(nsec: &str, opts: &StartOptions) -> Result<()> {
    let mut state = state();
    if state.is_some() {
        return Ok(());
    }
    let fallback = udp_port::fallback(opts)?;
    let opts = fallback.as_ref().unwrap_or(opts);
    let identity = Identity::from_secret_key(decode_nsec(nsec).context("nsec")?);
    let yaml = config_yaml(opts)?;
    let own = own_devices::OwnDevices::parse_for(&opts.own_devices, opts.read_anyone)?;
    let relay_socket = relay_link::socket_path(&opts.relay_socket)?;
    if let Some(path) = &relay_socket {
        // A socket file left by a run that was killed would fail the bind.
        let _ = std::fs::remove_file(path);
    }
    let config = mesh_config(&yaml)?;
    drop(yaml);

    let node::Spawned { npub, address, mtu, tun, control, stop: stop_tx, thread: node_thread } =
        node::spawn(identity, config, "fips-node")?;
    tracing::info!(%npub, %address, mtu, "fips mesh started");

    // One stack serves and reads over the TUN. It starts with sharing off.
    let ctl = stack::Control::new();
    ctl.set_limits(serve_limits(opts));
    let stack_ctl = ctl.clone();
    let (to_mesh, from_mesh) = tun;
    // Own-devices mode: strangers' packets stop here, before the owner's
    // stack, and go to their own capped one or nowhere.
    let mut stranger_side = None;
    let from_mesh = match &own {
        None => from_mesh,
        Some(own) => {
            let (to_stack, stack_rx) = std::sync::mpsc::channel();
            // Strangers' stack: the door while sharing, and the vaults read
            // without a dial (read_anyone), whose packets are not own devices'.
            let to_strangers = if opts.strangers_port != 0 || opts.read_anyone {
                let (tx, rx) = std::sync::mpsc::channel();
                // The app's limit is the strangers' total: own devices stay uncapped.
                match strangers::Strangers::start(address, mtu, to_mesh.clone(), rx, opts.max_serve_bytes) {
                    Ok(s) => stranger_side = Some(s),
                    Err(e) => {
                        let _ = stop_tx.send(());
                        let _ = node_thread.join();
                        return Err(e);
                    }
                }
                Some(tx)
            } else {
                None
            };
            let addresses = own.addresses.clone();
            let filter = std::thread::Builder::new().name("fips-own-only".into()).spawn(move || {
                own_devices::filter(from_mesh, address, addresses, to_stack, to_strangers)
            });
            if let Err(e) = filter {
                if let Some(s) = stranger_side.take() {
                    s.stop();
                }
                let _ = stop_tx.send(());
                let _ = node_thread.join();
                return Err(e.into());
            }
            stack_rx
        }
    };
    let stack_thread = std::thread::Builder::new().name("fips-stack".into()).spawn(move || {
        if let Err(e) = stack::run_with(address, mtu, to_mesh, from_mesh, &stack_ctl) {
            tracing::warn!("fips stack stopped: {e:#}");
        }
    });
    let stack_thread = match stack_thread {
        Ok(t) => t,
        Err(e) => {
            if let Some(s) = stranger_side.take() {
                s.stop();
            }
            let _ = stop_tx.send(());
            let _ = node_thread.join();
            return Err(e.into());
        }
    };
    let peers = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sessions = Arc::new(std::sync::Mutex::new(Vec::new()));
    let peer_watch = PeerWatch::start(control.clone(), peers.clone(), sessions.clone());
    *state = Some(Running {
        npub,
        address,
        started: Instant::now(),
        exported: None,
        reading: Vec::new(),
        ctl,
        control,
        stack_thread,
        relay_socket,
        own,
        strangers: stranger_side,
        strangers_port: opts.strangers_port,
        read_anyone: opts.read_anyone,
        stop: stop_tx,
        node_thread,
        peers,
        sessions,
        peer_watch,
    });
    Ok(())
}

/// Share a local TCP port (the relay, which also serves Blossom) on mesh :80.
/// Sharing one port at a time; a different port needs `unexport` first.
/// In own-devices mode `port` is for own devices only; strangers go to
/// `strangers_port` at the same time.
pub fn export(port: u16) -> i32 {
    let mut state = state();
    let Some(run) = state.as_mut() else { return ERR_NOT_RUNNING };
    // After the total cap turned sharing off, sharing again starts a new count.
    if !run.cap_reached() {
        match run.exported {
            Some(p) if p == port => return 0,
            Some(_) => return ERR_ALREADY_EXPORTED,
            None => {}
        }
    }
    if !share_split(&run.ctl, run.strangers.as_ref(), port, run.strangers_port) {
        return ERR_START;
    }
    run.exported = Some(port);
    0
}

/// Own devices' stack to `port`, strangers' to `strangers_port`. Strangers
/// first, so a failure leaves nothing shared.
fn share_split(own: &stack::Control, strangers: Option<&strangers::Strangers>, port: u16, strangers_port: u16) -> bool {
    // The relay port is never the strangers' door.
    if strangers.is_some() && strangers_port == port {
        return false;
    }
    if strangers.is_some_and(|s| !s.share(Some(strangers_port))) {
        return false;
    }
    if !own.set_serve(Some(SocketAddr::from(([127, 0, 0, 1], port)))) {
        if let Some(s) = strangers {
            s.share(None);
        }
        return false;
    }
    true
}

/// Stop sharing. Friends' connections in progress are cut; reading continues.
pub fn unexport() -> i32 {
    let mut state = state();
    let Some(run) = state.as_mut() else { return ERR_NOT_RUNNING };
    run.exported = None;
    let strangers_off = run.strangers.as_ref().is_none_or(|s| s.share(None));
    if !run.ctl.set_serve(None) || !strangers_off {
        return ERR_START;
    }
    0
}

/// A loopback URL base, `http://127.0.0.1:<port>/<token>`, whose requests
/// reach `npub`'s port `to` over the mesh (`MESH_PORT` is where a vault shares
/// its relay): append the path (`/<sha256>`,
/// or nothing for the relay). The token keeps other apps on the phone out, so
/// it is never logged or put in `status_json`. The same npub
/// and port get the same URL; another port gets its own, with its own token.
/// `to` must come from an address the app checked, never from a page's
/// request: nothing in the request can change where a door goes. A request may
/// ask to be told when it never left (stack.rs `ATTEMPT`). Any npub works (see `IngressRoute`): one the node did
/// not start with is added as a peer, found through its Nostr advert.
/// Waits up to 10 s for the node: call it off the UI thread. At most 32
/// doors stay open; opening one more closes the least recently read.
pub fn ingress(npub: &str, to: u16) -> Result<String, i32> {
    if to == 0 {
        return Err(ERR_CONFIG);
    }
    let (route, control) = match state().as_ref() {
        Some(run) => (ingress_route(run.own.as_ref(), run.read_anyone, npub), run.control.clone()),
        None => return Err(ERR_NOT_RUNNING),
    };
    let Ok(peer) = PeerIdentity::from_npub(npub) else { return Err(ERR_BAD_NPUB) };
    match route {
        IngressRoute::Refuse => return Err(ERR_NOT_OWN),
        // A dial sends this node's address: own devices, or an open node.
        // Outside the state lock: the rx loop answers, and never takes that lock.
        IngressRoute::Dial => {
            if let Err(e) = add_peer(&control, npub) {
                tracing::warn!("mesh add peer {npub}: {e:#}");
                return Err(ERR_START);
            }
        }
        // No offer: the session finds the vault through the seeds. FIPS still
        // needs the vault's key: the mesh address is a hash prefix, and with
        // no key a TUN packet gets no-route and a lookup answer is dropped
        // (Tron, #1030). `cache_identity` puts it in the identity cache with no dial.
        // Unseeded, the read is no-route: fail like a dial that failed, so the
        // app falls back to the URL instead of keeping a dead mesh one (Tron, #1030 F5).
        IngressRoute::ViaMesh => {
            // Checked on every ask: the parent can drop at any time (§5 of the
            // 2026-11-08 reach test). A direct peer (a nearby link) needs none.
            let tree = || control_request(&control, "show_tree", serde_json::json!({}));
            if !nearby::is_direct_peer(&control, &peer.npub()) && !has_tree_parent(tree().as_ref().ok().and_then(|d| d.as_ref())) {
                return Err(ERR_NO_TREE);
            }
            if let Err(e) = seed_identity(&control, npub) {
                tracing::warn!("mesh seed identity {npub}: {e:#}");
                return Err(ERR_START);
            }
        }
    }
    let mut state = state();
    let Some(run) = state.as_mut() else { return Err(ERR_NOT_RUNNING) };
    let via_mesh = route == IngressRoute::ViaMesh;
    let ctl = match (via_mesh, run.strangers.as_ref()) {
        (false, _) => run.ctl.clone(),
        (true, Some(s)) => s.ctl.clone(),
        // read_anyone always starts the strangers' stack.
        (true, None) => return Err(ERR_START),
    };
    match ctl.connect_port(peer.address().to_ipv6(), to) {
        Ok(reader) => {
            let port = reader.port;
            // Most recently read last; past the cap the stalest listener goes,
            // matching the node's own cap on peers added this way.
            for old in note_read(&mut run.reading, Reading { npub: npub.to_string(), port, to, via_mesh }) {
                if let Ok(id) = PeerIdentity::from_npub(&old.npub) {
                    let ctl = match (old.via_mesh, run.strangers.as_ref()) {
                        (true, Some(s)) => &s.ctl,
                        _ => &run.ctl,
                    };
                    ctl.close_connect(id.address().to_ipv6(), old.to);
                }
            }
            Ok(reader.url())
        }
        Err(e) => {
            tracing::warn!("mesh ingress {npub}: {e:#}");
            Err(ERR_START)
        }
    }
}

/// Put `new` last, once per npub and port, and hand back what fell off the
/// front: those doors are to be closed.
fn note_read(reading: &mut Vec<Reading>, new: Reading) -> Vec<Reading> {
    reading.retain(|r| (&r.npub, r.to) != (&new.npub, new.to));
    reading.push(new);
    let over = reading.len().saturating_sub(MAX_READING);
    reading.drain(..over).collect()
}

/// How `ingress` reaches a vault.
#[derive(Debug, PartialEq, Clone, Copy)]
enum IngressRoute {
    /// Add it as a peer and dial it: it gets this node's address.
    Dial,
    /// Over the mesh through the seeds, no offer: it never learns the address.
    ViaMesh,
    /// Outside own devices, and reading anyone is off (ERR_NOT_OWN).
    Refuse,
}

fn ingress_route(own: Option<&own_devices::OwnDevices>, read_anyone: bool, npub: &str) -> IngressRoute {
    match own {
        None => IngressRoute::Dial,
        Some(o) if o.contains(npub) => IngressRoute::Dial,
        Some(_) if read_anyone => IngressRoute::ViaMesh,
        Some(_) => IngressRoute::Refuse,
    }
}

/// Doors (npub and port) open for reading at once (the node keeps as many runtime peers).
const MAX_READING: usize = 32;

/// How long `ingress` waits for the node to take a new peer.
const ADD_PEER_TIMEOUT: Duration = Duration::from_secs(10);

/// Ask the node to dial `npub` through its advert. A known peer is a no-op.
fn add_peer(
    control: &crate::node::NodeControl,
    npub: &str,
) -> Result<()> {
    control_request(control, "add_peer", serde_json::json!({ "npub": npub })).map(|_| ())
}

/// Put `npub`'s key in the node's identity cache and do nothing else: no
/// peer, dial, offer, lookup or session, and no cap (fork `cache_identity`).
/// The read's own packets then find the vault through the tree, so it never
/// learns this node's address.
fn seed_identity(
    control: &crate::node::NodeControl,
    npub: &str,
) -> Result<()> {
    control_request(control, "cache_identity", serde_json::json!({ "npub": npub })).map(|_| ())
}

/// The `show_tree` answer says this node hangs off a tree. Anything
/// else (an error, no data, an older fork without the command) is no parent:
/// the read is refused rather than sent into no route.
fn has_tree_parent(data: Option<&serde_json::Value>) -> bool {
    data.is_some_and(|d| d["is_root"] == false && d["depth"].as_u64().is_some_and(|n| n > 0))
}

/// How long one peer read waits for the node. A busy node reads as no peers
/// until the next read.
const STATUS_PEERS_TIMEOUT: Duration = Duration::from_millis(500);

/// Npubs of the node's peers: devices on a direct link to this one, which is
/// what "in reach" means to the app, from `show_peers`. Every row counts, `stale`
/// too: that only means quiet for a heartbeat interval, and the node drops
/// a dead link itself.
fn mesh_peers(control: &crate::node::NodeControl) -> Result<Vec<String>> {
    control_request_within(control, "show_peers", serde_json::json!({}), STATUS_PEERS_TIMEOUT).map(|d| peer_npubs(d.as_ref()))
}

/// The npubs in a `peers` answer, in order, without repeats.
fn peer_npubs(data: Option<&serde_json::Value>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for row in data.and_then(|d| d["peers"].as_array()).into_iter().flatten() {
        if let Some(npub) = row["npub"].as_str().filter(|n| n.starts_with("npub1"))
            && !out.iter().any(|n| n == npub)
        {
            out.push(npub.to_string());
        }
    }
    out
}

/// One control command, answered by the node's rx loop. Its data on "ok".
fn control_request(
    control: &crate::node::NodeControl,
    command: &str,
    params: serde_json::Value,
) -> Result<Option<serde_json::Value>> {
    control_request_within(control, command, params, ADD_PEER_TIMEOUT)
}

/// [`control_request`] with its own wait.
fn control_request_within(
    control: &crate::node::NodeControl,
    command: &str,
    params: serde_json::Value,
    timeout: Duration,
) -> Result<Option<serde_json::Value>> {
    control.request(command, params, timeout)
}

/// Stop the node, and the stack with it.
pub fn stop() {
    let Some(mut run) = state().take() else { return };
    // Stacks first, so their resets still have a node to leave through.
    if let Some(s) = run.strangers.take() {
        s.stop();
    }
    run.ctl.stop();
    if let Some(w) = run.peer_watch.take() {
        w.stop();
    }
    let _ = run.stack_thread.join();
    let _ = run.stop.send(());
    let _ = run.node_thread.join();
    if let Some(path) = &run.relay_socket {
        let _ = std::fs::remove_file(path);
    }
    tracing::info!("fips mesh stopped");
}

/// The last status served, for a poll that finds the state busy.
static LAST_STATUS: Mutex<String> = Mutex::new(String::new());

/// Never waits: `start` holds the state for the whole node spawn, and this is
/// polled on the iOS and Mac main thread. A busy state returns the last status.
pub fn status_json() -> String {
    let state = match STATE.try_lock() {
        Ok(g) => g,
        Err(std::sync::TryLockError::Poisoned(e)) => e.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => {
            let last = LAST_STATUS.lock().unwrap_or_else(|e| e.into_inner());
            return if last.is_empty() { "{\"running\":false}".into() } else { last.clone() };
        }
    };
    let json = status_of(state.as_ref());
    // Stored under the state lock, so an older read never overwrites a newer one.
    *LAST_STATUS.lock().unwrap_or_else(|e| e.into_inner()) = json.clone();
    json
}

fn status_of(state: Option<&Running>) -> String {
    let status = match state {
        None => Status {
            running: false,
            npub: None,
            address: None,
            uptime_s: 0,
            exported: Vec::new(),
            peers: Vec::new(),
            sessions: Vec::new(),
            reading: Vec::new(),
            counters: CountersOut::default(),
            cap_reached: false,
            max_serve_bytes: 0,
            relay_link: false,
            strangers: None,
        },
        Some(run) => Status {
            running: true,
            npub: Some(run.npub.clone()),
            address: Some(run.address.to_string()),
            uptime_s: run.started.elapsed().as_secs(),
            exported: run.exported.filter(|_| !run.cap_reached()).into_iter().collect(),
            peers: run.peers.lock().map(|p| p.clone()).unwrap_or_default(),
            sessions: run.sessions.lock().map(|p| p.clone()).unwrap_or_default(),
            reading: run.reading.iter().map(|r| Reading { npub: r.npub.clone(), port: r.port, to: r.to, via_mesh: r.via_mesh }).collect(),
            counters: CountersOut::from(&run.ctl.counters),
            cap_reached: run.cap_reached(),
            max_serve_bytes: run.serve_total(),
            relay_link: run.relay_socket.is_some(),
            strangers: run.strangers.as_ref().map(|s| {
                let get = |a: &std::sync::atomic::AtomicU64| a.load(Ordering::Relaxed);
                let c = &s.counters;
                StrangersOut {
                    open: c.open.load(Ordering::Relaxed),
                    total: get(&c.total),
                    refused: get(&c.refused) + get(&s.ctl.counters.served_refused),
                    rx: get(&c.rx),
                    tx: get(&c.tx),
                }
            }),
        },
    };
    serde_json::to_string(&status).unwrap_or_else(|_| "{\"running\":false}".into())
}

pub fn init_logging() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        use tracing_subscriber::prelude::*;
        let filter = tracing_subscriber::EnvFilter::try_from_default_env()
            .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info,nostr_relay_pool=warn"));
        #[cfg(target_os = "android")]
        let _ = tracing_subscriber::registry()
            .with(filter)
            .with(tracing_android::layer("FipsMesh").ok())
            .try_init();
        // The Mac app is sandboxed and launched with no terminal, so stdout is
        // lost and its container is TCC-locked to other tools. The unified log
        // is the one place seed links and sessions can be read back:
        // `log show --predicate 'subsystem == "com.bitvora.haven" AND category == "fips-mesh"'`.
        #[cfg(target_os = "macos")]
        let _ = tracing_subscriber::registry()
            .with(filter)
            .with(tracing_subscriber::fmt::layer())
            .with(tracing_oslog::OsLogger::new("com.bitvora.haven", "fips-mesh"))
            .try_init();
        #[cfg(not(any(target_os = "android", target_os = "macos")))]
        let _ = tracing_subscriber::registry()
            .with(filter)
            .with(tracing_subscriber::fmt::layer())
            .try_init();
    });
}

mod c_api;

#[cfg(target_os = "android")]
mod jni_api {
    use super::*;
    use jni::JNIEnv;
    use jni::objects::{JClass, JString};
    use jni::sys::{jint, jstring};

    fn jstr(env: &mut JNIEnv, s: &JString) -> Option<String> {
        env.get_string(s).ok().map(Into::into)
    }

    fn out(env: &mut JNIEnv, s: String) -> jstring {
        env.new_string(s).map(|s| s.into_raw()).unwrap_or(std::ptr::null_mut())
    }

    /// A panic must not unwind across JNI; report it as a failure code.
    fn guarded<T>(fallback: T, f: impl FnOnce() -> T + std::panic::UnwindSafe) -> T {
        std::panic::catch_unwind(f).unwrap_or(fallback)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeStart(
        mut env: JNIEnv,
        _class: JClass,
        nsec: JString,
        options_json: JString,
    ) -> jint {
        init_logging();
        let Some(nsec) = jstr(&mut env, &nsec).map(Zeroizing::new) else { return ERR_CONFIG };
        let opts_raw = jstr(&mut env, &options_json).unwrap_or_default();
        let opts: StartOptions = if opts_raw.trim().is_empty() {
            StartOptions::default()
        } else {
            match serde_json::from_str(&opts_raw) {
                Ok(o) => o,
                Err(e) => {
                    tracing::warn!("mesh options: {e}");
                    return ERR_CONFIG;
                }
            }
        };
        if decode_nsec(&nsec).is_err() || config_yaml(&opts).is_err() {
            return ERR_CONFIG;
        }
        guarded(ERR_START, move || match start(&nsec, &opts) {
            Ok(()) => 0,
            Err(e) => {
                tracing::warn!("mesh start failed: {e:#}");
                ERR_START
            }
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeGenerateNsec(
        mut env: JNIEnv,
        _class: JClass,
    ) -> jstring {
        let nsec = guarded(None, || Some(generate_nsec()));
        match nsec {
            Some(n) => out(&mut env, n),
            None => std::ptr::null_mut(),
        }
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeStatusJSON(
        mut env: JNIEnv,
        _class: JClass,
    ) -> jstring {
        let s = guarded("{\"running\":false}".to_string(), status_json);
        out(&mut env, s)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeExport(
        _env: JNIEnv,
        _class: JClass,
        port: jint,
    ) -> jint {
        let Ok(port) = u16::try_from(port) else { return ERR_CONFIG };
        guarded(ERR_START, move || export(port))
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeUnexport(
        _env: JNIEnv,
        _class: JClass,
    ) -> jint {
        guarded(ERR_START, unexport)
    }

    #[unsafe(no_mangle)]
    /// The URL base, or the negative code as text ("-3"): JNI has no out-params.
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeIngress(
        mut env: JNIEnv,
        _class: JClass,
        npub: JString,
    ) -> jstring {
        let result = match jstr(&mut env, &npub) {
            Some(npub) => guarded(Err(ERR_START), move || ingress(&npub, MESH_PORT)),
            None => Err(ERR_BAD_NPUB),
        };
        out(&mut env, result.unwrap_or_else(|code| code.to_string()))
    }

    #[unsafe(no_mangle)]
    /// `nativeIngress` to any port of `npub`, 1 to 65535 ("-1" otherwise).
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeIngressPort(
        mut env: JNIEnv,
        _class: JClass,
        npub: JString,
        port: jint,
    ) -> jstring {
        let result = match (jstr(&mut env, &npub), u16::try_from(port)) {
            (Some(npub), Ok(port)) => guarded(Err(ERR_START), move || ingress(&npub, port)),
            (None, _) => Err(ERR_BAD_NPUB),
            (_, Err(_)) => Err(ERR_CONFIG),
        };
        out(&mut env, result.unwrap_or_else(|code| code.to_string()))
    }

    /// The result JSON of [`relay_push`], or a negative code as a string, the
    /// way `nativeIngress` answers. Blocks up to `timeout_ms`: call it off the
    /// main thread.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeRelayPush(
        mut env: JNIEnv,
        _class: JClass,
        relay_npub: JString,
        events_json: JString,
        timeout_ms: jint,
    ) -> jstring {
        let relay = jstr(&mut env, &relay_npub);
        let events = jstr(&mut env, &events_json);
        let timeout = Duration::from_millis(timeout_ms.max(0) as u64);
        let result = match (relay, events) {
            (None, _) => Err(ERR_BAD_NPUB),
            (_, None) => Err(ERR_BAD_EVENTS),
            (Some(relay), Some(events)) => guarded(Err(ERR_START), move || relay_push(&relay, &events, timeout)),
        };
        out(&mut env, result.unwrap_or_else(|code| code.to_string()))
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeStop(
        _env: JNIEnv,
        _class: JClass,
    ) {
        guarded((), stop);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_config_the_app_generates_validates() {
        let phone = Identity::generate().npub();
        let shapes = [
            StartOptions::default(),
            StartOptions { peers: vec![phone.clone()], relays: vec!["wss://nos.lol".into()], lan: true, ..Default::default() },
            StartOptions {
                own_devices: vec![phone.clone()],
                strangers_port: 7778,
                public_seeds: true,
                relay_socket: "/tmp/nvr-test.sock".into(),
                ..Default::default()
            },
        ];
        for opts in shapes {
            let yaml = config_yaml(&opts).unwrap();
            mesh_config(&yaml).unwrap_or_else(|e| panic!("{e:#}\n{}", yaml.as_str()));
        }
    }

    /// `no_advert` stops the ad and nothing else: peers are still found by
    /// their ads, and the node still signals over the same relays.
    #[test]
    fn no_advert_posts_no_ad_and_still_finds_peers() {
        let phone = Identity::generate().npub();
        let shape = |no_advert| StartOptions {
            peers: vec![phone.clone()],
            relays: vec!["wss://relay.primal.net".into()],
            read_anyone: true,
            public_seeds: true,
            no_advert,
            ..Default::default()
        };
        let quiet = mesh_config(&config_yaml(&shape(true)).unwrap()).unwrap();
        let loud = mesh_config(&config_yaml(&shape(false)).unwrap()).unwrap();
        assert!(!quiet.node.rendezvous.nostr.advertise, "no ad");
        assert!(quiet.transports.udp.iter().all(|(_, u)| !u.advertise_on_nostr()));
        assert!(loud.node.rendezvous.nostr.advertise, "the default posts it, as before");
        assert!(loud.transports.udp.iter().all(|(_, u)| u.advertise_on_nostr()));
        assert!(quiet.node.rendezvous.nostr.enabled);
        assert_eq!(quiet.node.rendezvous.nostr.advert_relays, loud.node.rendezvous.nostr.advert_relays);
        assert_eq!(quiet.node.rendezvous.nostr.dm_relays, loud.node.rendezvous.nostr.dm_relays);
        assert_eq!(quiet.peers.len(), loud.peers.len());
        assert!(quiet.peers.iter().any(|p| p.npub == phone && p.via_nostr));
        // The app's options JSON, and one without the key (Android, Mac, box).
        assert!(serde_json::from_str::<StartOptions>(r#"{"no_advert":true}"#).unwrap().no_advert);
        assert!(!serde_json::from_str::<StartOptions>("{}").unwrap().no_advert);
    }

    /// With no ad, the engine also posts no kind 10050 relay list until a peer
    /// that uses Nostr is configured or added (fork patch K). The public seeds
    /// must not count as one, or the Mac's page-only engine would post it
    /// again. A device brings it back, and so does any npub in `peers`: the
    /// iPhone's two join.fips.network nodes are dialed over Nostr.
    #[test]
    fn public_seeds_alone_leave_the_relay_list_unposted() {
        let phone = Identity::generate().npub();
        let nostr_peers = |own_devices: Vec<String>, peers: Vec<String>| {
            let opts = StartOptions { own_devices, peers, read_anyone: true, public_seeds: true, no_advert: true, ..Default::default() };
            let config = mesh_config(&config_yaml(&opts).unwrap()).unwrap();
            assert!(!config.peers.is_empty(), "the seeds are configured");
            config.peers.iter().filter(|p| p.uses_nostr()).map(|p| p.npub.clone()).collect::<Vec<_>>()
        };
        assert!(nostr_peers(vec![], vec![]).is_empty());
        assert_eq!(nostr_peers(vec![phone.clone()], vec![]), vec![phone.clone()]);
        assert_eq!(nostr_peers(vec![], vec![phone.clone()]), vec![phone]);
    }

    /// Every app config pins the UDP MTU: 1357 on iOS and the Mac (FIPS
    /// Node's), 1280 on Android so phones on narrow carrier paths keep
    /// today's packet size.
    #[test]
    fn every_app_config_pins_udp_mtu() {
        let want: u16 = if cfg!(target_vendor = "apple") { 1357 } else { 1280 };
        let phone = Identity::generate().npub();
        for opts in [
            StartOptions::default(),
            StartOptions { peers: vec![phone.clone()], lan: true, ..Default::default() },
            StartOptions { own_devices: vec![phone], public_seeds: true, read_anyone: true, ..Default::default() },
        ] {
            let config = mesh_config(&config_yaml(&opts).unwrap()).unwrap();
            let udp: Vec<u16> = config.transports.udp.iter().map(|(_, u)| u.mtu()).collect();
            assert_eq!(udp, vec![want], "udp mtu");
        }
    }

    /// The engine's `node` sections ignore keys they do not know, so a key
    /// renamed or dropped upstream (as `node.identity.nsec` was) would vanish
    /// with no error. Every key the template writes must come back when the
    /// parsed config is written out again.
    #[test]
    fn every_key_the_template_sets_is_one_the_engine_reads() {
        fn missing(set: &serde_yaml::Value, read: &serde_yaml::Value, at: &str, out: &mut Vec<String>) {
            use serde_yaml::Value;
            match (set, read) {
                (Value::Mapping(set), Value::Mapping(read)) => {
                    for (k, v) in set {
                        let key = k.as_str().unwrap_or("?");
                        let path = if at.is_empty() { key.to_string() } else { format!("{at}.{key}") };
                        match read.get(k) {
                            Some(r) => missing(v, r, &path, out),
                            // An empty list the engine leaves out when written back.
                            None if v.as_sequence().is_some_and(|s| s.is_empty()) => {}
                            None => out.push(path),
                        }
                    }
                }
                (Value::Sequence(set), Value::Sequence(read)) => {
                    for (i, v) in set.iter().enumerate() {
                        match read.get(i) {
                            Some(r) => missing(v, r, &format!("{at}[{i}]"), out),
                            None => out.push(format!("{at}[{i}]")),
                        }
                    }
                }
                _ => {}
            }
        }
        let phone = Identity::generate().npub();
        let shapes = [
            StartOptions::default(),
            StartOptions { peers: vec![phone.clone()], relays: vec!["wss://relay.primal.net".into()], lan: true, ..Default::default() },
            StartOptions {
                own_devices: vec![phone.clone()],
                strangers_port: 7778,
                public_seeds: true,
                read_anyone: true,
                relay_socket: "/tmp/nvr-test.sock".into(),
                ..Default::default()
            },
        ];
        for opts in shapes {
            let yaml = config_yaml(&opts).unwrap();
            let set: serde_yaml::Value = serde_yaml::from_str(&yaml).unwrap();
            let read = serde_yaml::to_value(mesh_config(&yaml).unwrap()).unwrap();
            let mut out = Vec::new();
            missing(&set, &read, "", &mut out);
            assert!(out.is_empty(), "keys the engine drops: {out:?}\n{}", yaml.as_str());
        }
        // The control: a key the engine no longer reads is caught.
        let yaml = config_yaml(&StartOptions::default()).unwrap().replace("  leaf_only: true\n", "  leaf_only: true\n  identity:\n    nsec: \"x\"\n");
        let set: serde_yaml::Value = serde_yaml::from_str(&yaml).unwrap();
        let read = serde_yaml::to_value(mesh_config(&yaml).unwrap()).unwrap();
        let mut out = Vec::new();
        missing(&set, &read, "", &mut out);
        assert_eq!(out, vec!["node.identity.nsec".to_string()]);
    }

    /// The mesh key must survive a restart: a new npub on start unpairs every
    /// device. Starts the app's own config twice from one nsec (offline:
    /// no Nostr, loopback UDP) and checks both runs are that nsec's npub, and
    /// that the key is not in the config at all.
    /// A node config that touches no relay and binds loopback only.
    fn offline_yaml(opts: &StartOptions) -> String {
        config_yaml(opts)
            .unwrap()
            .replace("      enabled: true\n      advertise: true\n", "      enabled: false\n      advertise: false\n")
            .replace("    advertise_on_nostr: true\n", "    advertise_on_nostr: false\n")
            .replace(&format!("bind_addr: \"0.0.0.0:{}\"", opts.udp_port), "bind_addr: \"127.0.0.1:0\"")
    }

    /// Goes through `node::spawn`, the one door every node start (app,
    /// box, tests) uses, so dropping the call there fails this test.
    #[cfg(target_os = "macos")]
    #[test]
    fn a_mac_node_starts_with_connected_udp_off_unless_told() {
        // Only spawn sets it in this process, so "set" means a tester did,
        // or an earlier spawn already ran the same code.
        let told = std::env::var_os("FIPS_MACOS_CONNECTED_UDP").is_some()
            || std::env::var_os("FIPS_CONNECTED_UDP").is_some();
        let opts = StartOptions { read_anyone: true, ..Default::default() };
        let id = Identity::generate();
        let n = node::spawn(id, mesh_config(&offline_yaml(&opts)).unwrap(), "fips-test-mac-udp").expect("node");
        let after = std::env::var("FIPS_MACOS_CONNECTED_UDP");
        let _ = n.stop.send(());
        let _ = n.thread.join();
        if !told {
            assert_eq!(after.as_deref(), Ok("0"), "spawn must keep connected UDP off on a Mac");
        }
    }

    #[test]
    fn a_restart_keeps_the_npub() {
        let nsec = generate_nsec();
        let want = Identity::from_secret_key(decode_nsec(&nsec).unwrap()).npub();
        // read_anyone with no devices: own-devices mode, nothing dialed by Nostr.
        let opts = StartOptions { read_anyone: true, ..Default::default() };
        let yaml = config_yaml(&opts).unwrap();
        assert!(!yaml.contains("nsec") && !yaml.contains(nsec.as_str()), "{}", yaml.as_str());
        let offline = offline_yaml(&opts);
        let mut seen = Vec::new();
        for run in 0..2 {
            let id = Identity::from_secret_key(decode_nsec(&nsec).unwrap());
            let n = node::spawn(id, mesh_config(&offline).unwrap(), &format!("fips-test-restart-{run}")).expect("node");
            seen.push((n.npub.clone(), n.address));
            let _ = n.stop.send(());
            let _ = n.thread.join();
        }
        assert_eq!(seen[0].0, want, "first start runs as the nsec's npub");
        assert_eq!(seen[1], seen[0], "a restart keeps the npub and address");
        // The control: the engine's own constructor makes a new key each start.
        let fresh = fips::Node::new(mesh_config(&offline).unwrap()).unwrap().npub();
        assert_ne!(fresh, want, "Node::new ignores the app's key");
    }

    #[test]
    fn a_malformed_list_entry_stops_the_mesh_config() {
        let opts = StartOptions { own_devices: vec![Identity::generate().npub()], ..Default::default() };
        let yaml = config_yaml(&opts).unwrap();
        // The app writes this list itself (own devices): break the real line.
        let reserved = yaml.replace("reserved_npubs: [\"", "reserved_npubs: [\"npub1typo\", \"");
        assert_ne!(reserved, *yaml);
        assert!(serde_yaml::from_str::<Config>(&reserved).is_ok(), "parsing alone accepts the typo");
        let err = mesh_config(&reserved).expect_err("a typo in reserved_npubs must stop the start");
        assert!(format!("{err:#}").contains("reserved_npubs"), "{err:#}");
    }

    #[test]
    fn config_parses_with_and_without_peers() {
        for peers in [vec![], vec!["npub15mrkrlapfs52syawrthvyfhg349pkjd8zdkk6qfc4unj5jgxfwqsjmp6wn".to_string()]] {
            let opts = StartOptions { peers, relays: vec!["wss://nos.lol".into()], ..Default::default() };
            let yaml = config_yaml(&opts).unwrap();
            let cfg: Config = serde_yaml::from_str(&yaml).expect("parses");
            assert!(!cfg.node.control.enabled);
            assert!(cfg.node.leaf_only, "a phone must never carry other nodes' traffic");
            // Upstream's 128 on purpose: npubs are free, so a low cap lets a
            // handful of strangers hold every slot and lock the owner's own
            // phones out (Tron, #471). The serve caps bound what they can pull.
            assert_eq!(cfg.node.limits.max_peers, 128);
            assert_eq!(cfg.peers.len(), opts.peers.len());
        }
    }

    #[test]
    fn serve_limits_default_and_follow_the_owner() {
        let d = serve_limits(&StartOptions::default());
        assert_eq!((d.total_bytes, d.per_peer_bytes, d.per_peer_open), (DEFAULT_SERVE_TOTAL, SERVE_PER_PEER, SERVE_PER_PEER_OPEN));
        // A total below one visitor's share caps that share too.
        let small = serve_limits(&StartOptions { max_serve_bytes: 100 << 20, ..Default::default() });
        assert_eq!((small.total_bytes, small.per_peer_bytes), (100 << 20, 100 << 20));
        let opts: StartOptions = serde_json::from_str(r#"{"max_serve_bytes": 5368709120}"#).unwrap();
        assert_eq!(serve_limits(&opts).total_bytes, 5 << 30);
        let own = StartOptions { own_devices: vec![Identity::generate().npub()], max_serve_bytes: 100 << 20, ..Default::default() };
        assert_eq!(serve_limits(&own), stack::ServeLimits::default(), "own devices are not capped");
    }

    /// A vault read without a dial must have its key in the node's identity
    /// cache: FIPS cannot recover a key from a mesh address, and a packet to
    /// an uncached one is answered at once with ICMPv6 no-route (Tron, #1030).
    /// An offline node (no rendezvous, loopback UDP): send one packet to the
    /// vault through the node's TUN, before and after seed_identity.
    #[test]
    fn seed_identity_caches_the_vault_key_without_a_dial() {
        let nsec = generate_nsec();
        let yaml = (
            "node:\n  leaf_only: true\n  control:\n    enabled: false\n  rendezvous:\n    nostr:\n      enabled: false\ndns:\n  enabled: false\ntransports:\n  udp:\n    bind_addr: \"127.0.0.1:0\"\npeers: []\n"
        ).to_string();
        let config: Config = serde_yaml::from_str(&yaml).expect("test config");
        let node = node::spawn(Identity::from_secret_key(decode_nsec(&nsec).unwrap()), config, "fips-test-seed").expect("node");
        let (to_mesh, from_mesh) = &node.tun;
        // ICMPv6 destination unreachable back from the node within `wait`.
        let no_route = |dest: Ipv6Addr, wait: Duration| -> bool {
            let mut pkt = vec![0u8; 40];
            pkt[0] = 0x60;
            pkt[6] = 59; // no next header
            pkt[7] = 64;
            pkt[8..24].copy_from_slice(&node.address.octets());
            pkt[24..40].copy_from_slice(&dest.octets());
            to_mesh.blocking_send(pkt).expect("tun send");
            let end = Instant::now() + wait;
            while let Some(left) = end.checked_duration_since(Instant::now()) {
                match from_mesh.recv_timeout(left) {
                    Ok(p) if p.len() > 40 && p[6] == 58 && p[40] == 1 => return true,
                    Ok(_) => continue,
                    Err(_) => return false,
                }
            }
            false
        };
        let vault = Identity::generate();
        let vault_addr = vault.address().to_ipv6();
        // The control: an unseeded key is no-route, immediately.
        assert!(no_route(vault_addr, Duration::from_secs(2)), "control: an uncached key should be no-route");
        seed_identity(&node.control, &vault.npub()).unwrap();
        assert!(!no_route(vault_addr, Duration::from_millis(500)), "seed_identity left the vault's key out of the cache");
        // No cap: a feed of many authors seeds them all back to back, where
        // probe_start refused the 5th inside one probe window (Tron, #1030 F5).
        let others: Vec<Identity> = (0..8).map(|_| Identity::generate()).collect();
        for (i, other) in others.iter().enumerate() {
            seed_identity(&node.control, &other.npub()).unwrap_or_else(|e| panic!("seed {i}: {e:#}"));
        }
        for (i, other) in others.iter().enumerate() {
            assert!(!no_route(other.address().to_ipv6(), Duration::from_millis(500)), "seed {i} left its key out of the cache");
        }
        let _ = node.stop.send(());
        let _ = node.thread.join();
    }

    /// A `peers` answer gives each row's npub once, in order; junk rows and
    /// no answer give none.
    #[test]
    fn peer_npubs_reads_the_rows() {
        use serde_json::json;
        let a = Identity::generate().npub();
        let b = Identity::generate().npub();
        let data = json!({"peers": [{"npub": a, "connectivity": "connected"}, {"npub": b, "connectivity": "stale"}, {"npub": a}, {"npub": 7}, {}]});
        assert_eq!(peer_npubs(Some(&data)), vec![a, b]);
        assert!(peer_npubs(Some(&json!({"peers": []}))).is_empty());
        assert!(peer_npubs(Some(&json!({}))).is_empty());
        assert!(peer_npubs(None).is_empty());
    }

    /// Two offline nodes on loopback UDP, one dialing the other: each lists
    /// the other in `mesh_peers` once the link is up (`show_peers`).
    /// Before this, status `peers` was always empty and every "in reach" read
    /// false.
    #[test]
    fn mesh_peers_lists_a_linked_device() {
        let port = |s: std::net::UdpSocket| s.local_addr().unwrap().port();
        let b_port = port(std::net::UdpSocket::bind("127.0.0.1:0").unwrap());
        let yaml = |bind: String, peers: String| {
            format!(
                "node:\n  control:\n    enabled: false\n  rendezvous:\n    nostr:\n      enabled: false\ndns:\n  enabled: false\ntransports:\n  udp:\n    bind_addr: \"{bind}\"\n{peers}"
            )
        };
        let (a_nsec, b_nsec) = (generate_nsec(), generate_nsec());
        let b_npub = Identity::from_secret_key(decode_nsec(&b_nsec).unwrap()).npub();
        let a_npub = Identity::from_secret_key(decode_nsec(&a_nsec).unwrap()).npub();
        let b_cfg: Config = serde_yaml::from_str(&yaml(format!("127.0.0.1:{b_port}"), "peers: []\n".into())).unwrap();
        let b = node::spawn(Identity::from_secret_key(decode_nsec(&b_nsec).unwrap()), b_cfg, "fips-test-peers-b").expect("node b");
        assert!(mesh_peers(&b.control).unwrap().is_empty(), "control: no peers before the link");
        let dial_b = format!(
            "peers:\n  - npub: \"{b_npub}\"\n    addresses:\n      - transport: udp\n        addr: \"127.0.0.1:{b_port}\"\n    connect_policy: auto_connect\n"
        );
        let a_cfg: Config = serde_yaml::from_str(&yaml("127.0.0.1:0".into(), dial_b)).unwrap();
        let a = node::spawn(Identity::from_secret_key(decode_nsec(&a_nsec).unwrap()), a_cfg, "fips-test-peers-a").expect("node a");
        let end = Instant::now() + Duration::from_secs(15);
        let (mut on_a, mut on_b) = (Vec::new(), Vec::new());
        while Instant::now() < end {
            on_a = mesh_peers(&a.control).unwrap();
            on_b = mesh_peers(&b.control).unwrap();
            if on_a.contains(&b_npub) && on_b.contains(&a_npub) {
                break;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        assert_eq!(on_a, vec![b_npub], "a lists b");
        assert_eq!(on_b, vec![a_npub], "b lists a");
        for n in [a, b] {
            let _ = n.stop.send(());
            let _ = n.thread.join();
        }
    }

    /// A reading phone answers offers from its own devices only, or from no
    /// one: an open node would answer anyone who knows its npub, with its
    /// public and LAN address (Tron, #1023). On the master engine
    /// `policy: configured_only` answers only configured peers that use Nostr
    /// traversal, so "answered" is exactly the dialed npubs, and the public
    /// seeds (fixed addresses) are never answered by offer.
    #[test]
    fn read_anyone_answers_own_devices_only() {
        let answered = |opts: &StartOptions| -> Vec<String> {
            let cfg: Config = serde_yaml::from_str(&config_yaml(opts).unwrap()).unwrap();
            assert_eq!(cfg.node.rendezvous.nostr.policy, fips::config::NostrRendezvousPolicy::ConfiguredOnly);
            cfg.peers.iter().filter(|p| p.uses_nostr()).map(|p| p.npub.clone()).collect()
        };
        // An open phone now answers no one it was not told to dial.
        assert!(answered(&StartOptions { public_seeds: true, lan: true, ..Default::default() }).is_empty());
        let none = StartOptions { read_anyone: true, public_seeds: true, lan: true, ..Default::default() };
        assert!(answered(&none).is_empty());
        let mac = Identity::generate().npub();
        let mine = StartOptions { own_devices: vec![mac.clone()], read_anyone: true, public_seeds: true, ..Default::default() };
        assert_eq!(answered(&mine), vec![mac]);
        assert!(answered(&StartOptions { read_anyone: true, ..Default::default() }).is_empty());
    }

    /// Own devices are dialed; anyone else is read through the mesh with no
    /// offer when read_anyone is on, and refused when it is off.
    #[test]
    fn ingress_dials_own_devices_only() {
        let mac = Identity::generate().npub();
        let follow = Identity::generate().npub();
        let own = own_devices::OwnDevices::parse(std::slice::from_ref(&mac)).unwrap().unwrap();
        assert_eq!(ingress_route(None, false, &follow), IngressRoute::Dial, "an open node dials, as before");
        assert_eq!(ingress_route(Some(&own), true, &mac), IngressRoute::Dial);
        assert_eq!(ingress_route(Some(&own), true, &follow), IngressRoute::ViaMesh);
        assert_eq!(ingress_route(Some(&own), false, &follow), IngressRoute::Refuse);
        let empty = own_devices::OwnDevices::parse_for(&[], true).unwrap().unwrap();
        assert_eq!(ingress_route(Some(&empty), true, &follow), IngressRoute::ViaMesh);
        assert!(own_devices::OwnDevices::parse_for(&[], false).unwrap().is_none(), "no devices, not reading: open as before");
    }

    #[test]
    fn config_refuses_strings_that_would_rewrite_it() {
        let nsec = generate_nsec();
        let npub = "npub15mrkrlapfs52syawrthvyfhg349pkjd8zdkk6qfc4unj5jgxfwqsjmp6wn";
        // Tron's payloads: a second peer with an endpoint, an alias, a node subkey.
        let extra_peer = format!("{npub}\"\n    addresses:\n      - transport: udp\n        addr: \"203.0.113.7:4242\"\n    connect_policy: auto_connect\n  - npub: \"{npub}\" #");
        let alias = format!("{npub}\"\n    alias: \"pwned\" #");
        // Each is skipped as a bad npub: the start goes on, the payload never lands.
        for peers in [vec![extra_peer], vec![alias]] {
            let opts = StartOptions { peers, ..Default::default() };
            let yaml = config_yaml(&opts).unwrap();
            assert!(!yaml.contains("203.0.113.7") && !yaml.contains("pwned"), "{}", yaml.as_str());
            let cfg: Config = serde_yaml::from_str(&yaml).expect("parses");
            assert!(cfg.peers.is_empty());
        }
        // The key never reaches the template, so it cannot rewrite it; a
        // malformed one is refused before the node starts.
        let bad_nsec = format!("{nsec}\"\n  limits:\n    max_peers: 9999 #");
        assert!(start(&bad_nsec, &StartOptions::default()).is_err());
        assert!(!config_yaml(&StartOptions::default()).unwrap().contains("nsec"));
        // A relay is quoted, never parsed as YAML: the hostile string stays one URL.
        let relay = "wss://a\"]\n      dm_relays: [\"wss://b".to_string();
        let opts = StartOptions { relays: vec![relay.clone()], ..Default::default() };
        let cfg: Config = serde_yaml::from_str(&config_yaml(&opts).unwrap()).expect("parses");
        assert_eq!(cfg.node.rendezvous.nostr.advert_relays, vec![relay.clone()]);
        assert_eq!(cfg.node.rendezvous.nostr.dm_relays, vec![relay]);
        // Clean input still works, and a peer comes out as one plain auto-connect npub.
        let opts = StartOptions { peers: vec![npub.into()], ..Default::default() };
        let cfg: Config = serde_yaml::from_str(&config_yaml(&opts).unwrap()).unwrap();
        assert_eq!(cfg.peers.len(), 1);
        assert_eq!(cfg.peers[0].npub, npub);
        assert!(cfg.peers[0].alias.is_none());
    }

    #[test]
    fn the_inbound_filter_cap_admits_the_public_seeds_filter() {
        // The seed's FilterAnnounce measured 2026-11-08: fill 0.735, fpr 0.21.
        let seed_fpr = 0.735_f64.powi(5);
        let opts = StartOptions { public_seeds: true, ..Default::default() };
        let cfg = mesh_config(&config_yaml(&opts).unwrap()).unwrap();
        assert!(
            cfg.node.bloom.max_inbound_fpr > seed_fpr,
            "cap {} refuses the seed's filter (fpr {seed_fpr:.3})",
            cfg.node.bloom.max_inbound_fpr
        );
        // Still an antipoison cap: a near-saturated filter is refused.
        assert!(cfg.node.bloom.max_inbound_fpr < 0.9_f64.powi(5));
    }

    #[test]
    fn status_is_stopped_before_start() {
        let v: serde_json::Value = serde_json::from_str(&status_json()).unwrap();
        assert_eq!(v["running"], false);
        assert_eq!(v["exported"], serde_json::json!([]));
        assert_eq!(v["reading"], serde_json::json!([]));
        assert_eq!(v["counters"]["served_open"], 0);
        assert_eq!(v["counters"]["read_rx"], 0);
    }

    #[test]
    fn status_does_not_wait_on_a_held_state() {
        let held = state();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || tx.send(status_json()).unwrap());
        let got = rx.recv_timeout(Duration::from_secs(2)).expect("status_json waited on the state lock");
        drop(held);
        let v: serde_json::Value = serde_json::from_str(&got).unwrap();
        assert!(v.get("running").is_some());
    }

    #[test]
    fn c_api_reports_codes_and_strings() {
        use std::ffi::{CStr, CString};
        let status = c_api::NvFipsStatusJSON();
        assert!(unsafe { CStr::from_ptr(status) }.to_str().unwrap().starts_with("{\"running\":false"));
        c_api::NvFipsFreeString(status);
        c_api::NvFipsFreeString(std::ptr::null_mut());
        let nsec = c_api::NvFipsGenerateNsec();
        assert!(unsafe { CStr::from_ptr(nsec) }.to_str().unwrap().starts_with("nsec1"));
        c_api::NvFipsFreeString(nsec);
        assert_eq!(c_api::NvFipsStart(std::ptr::null(), std::ptr::null()), ERR_CONFIG);
        let bad = CString::new("{not json").unwrap();
        let key = CString::new("nsec1x").unwrap();
        assert_eq!(c_api::NvFipsStart(key.as_ptr(), bad.as_ptr()), ERR_CONFIG);
        let empty = CString::new("").unwrap();
        assert_eq!(c_api::NvFipsStart(key.as_ptr(), empty.as_ptr()), ERR_CONFIG, "bad nsec is a config error");
        let mut url = std::ptr::null_mut();
        assert_eq!(c_api::NvFipsIngress(std::ptr::null(), &mut url), ERR_BAD_NPUB);
        let npub = CString::new("npub1nope").unwrap();
        assert_eq!(c_api::NvFipsIngress(npub.as_ptr(), std::ptr::null_mut()), ERR_CONFIG);
        assert_eq!(c_api::NvFipsIngress(npub.as_ptr(), &mut url), ERR_NOT_RUNNING);
        assert!(url.is_null(), "no URL on failure");
        assert_eq!(c_api::NvFipsExport(4869), ERR_NOT_RUNNING);
    }

    #[test]
    fn a_closed_read_port_is_reopened_fresh() {
        let ctl = stack::Control::new();
        let peer: Ipv6Addr = "fd00::1".parse().unwrap();
        let first = ctl.connect_port(peer, MESH_PORT).unwrap();
        assert_eq!(ctl.connect_port(peer, MESH_PORT).unwrap(), first, "reused while open");
        ctl.close_connect(peer, MESH_PORT);
        assert!(ctl.connect_ports().is_empty());
        let second = ctl.connect_port(peer, MESH_PORT).unwrap();
        assert_ne!(second.port, first.port, "a fresh listener, not the closed one");
        assert_ne!(second.url(), first.url(), "and a fresh token");
        ctl.close_connect("fd00::2".parse().unwrap(), MESH_PORT); // never opened: no-op
        assert_eq!(ctl.connect_ports(), vec![(peer, MESH_PORT, second.port)]);
    }

    #[test]
    fn a_mesh_read_waits_for_a_tree_parent() {
        use serde_json::json;
        assert!(has_tree_parent(Some(&json!({"is_root": false, "depth": 4}))));
        assert!(!has_tree_parent(Some(&json!({"is_root": true, "depth": 0}))), "its own root: no route");
        assert!(!has_tree_parent(Some(&json!({"is_root": false, "depth": 0}))));
        assert!(!has_tree_parent(Some(&json!({}))), "an answer without the fields is no parent");
        assert!(!has_tree_parent(None), "no answer (old fork, node busy) is no parent");
    }

    #[test]
    fn ingress_and_unexport_need_a_running_node() {
        assert_eq!(unexport(), ERR_NOT_RUNNING);
        assert_eq!(ingress("npub1nope", MESH_PORT), Err(ERR_NOT_RUNNING));
        assert_eq!(ingress("npub1nope", 8080), Err(ERR_NOT_RUNNING));
        assert_eq!(ingress("npub1nope", 0), Err(ERR_CONFIG));
    }

    #[test]
    fn doors_are_counted_and_dropped_by_npub_and_port() {
        let door = |npub: &str, to: u16| Reading { npub: npub.into(), port: to, to, via_mesh: true };
        let mut reading = Vec::new();
        for to in 1..=MAX_READING as u16 {
            assert!(note_read(&mut reading, door("a", to)).is_empty());
        }
        // Read again: the same door moves to the back, nothing is dropped.
        assert!(note_read(&mut reading, door("a", 1)).is_empty());
        assert_eq!(reading.len(), MAX_READING);
        // The same port of another npub is another door: the stalest one goes.
        let gone = note_read(&mut reading, door("b", 1));
        assert_eq!(gone.iter().map(|r| (r.npub.as_str(), r.to)).collect::<Vec<_>>(), [("a", 2)]);
        assert_eq!(reading.len(), MAX_READING);
    }

    // Two stacks wired TUN to TUN in-process, no FIPS node: what the stack
    // does with sharing, reading, counters and stop.
    mod two_stacks {
        use crate::MESH_PORT;
        use crate::stack::{self, Control};
        use std::io::{Read, Write};
        use std::net::{Ipv6Addr, SocketAddr, TcpListener, TcpStream};
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, Ordering};
        use std::thread::JoinHandle;
        use std::time::{Duration, Instant};

        const A: Ipv6Addr = Ipv6Addr::new(0xfd00, 0, 0, 0, 0, 0, 0, 0xa);
        const B: Ipv6Addr = Ipv6Addr::new(0xfd00, 0, 0, 0, 0, 0, 0, 0xb);

        struct Side {
            ctl: Arc<Control>,
            thread: JoinHandle<()>,
            /// Set to drop every packet between the two sides, as a lost path would.
            cut: Arc<AtomicBool>,
        }

        /// Start stacks at A and B; each one's outbound packets are the other's inbound.
        fn pair() -> (Side, Side) {
            let (a_out, mut a_out_rx) = tokio::sync::mpsc::channel::<Vec<u8>>(1024);
            let (b_out, mut b_out_rx) = tokio::sync::mpsc::channel::<Vec<u8>>(1024);
            let (a_in_tx, a_in) = std::sync::mpsc::channel();
            let (b_in_tx, b_in) = std::sync::mpsc::channel();
            let cut = Arc::new(AtomicBool::new(false));
            let (cut_ab, cut_ba) = (cut.clone(), cut.clone());
            std::thread::spawn(move || {
                while let Some(p) = a_out_rx.blocking_recv() {
                    if cut_ab.load(Ordering::Relaxed) {
                        continue;
                    }
                    let _ = b_in_tx.send(p);
                }
            });
            std::thread::spawn(move || {
                while let Some(p) = b_out_rx.blocking_recv() {
                    if cut_ba.load(Ordering::Relaxed) {
                        continue;
                    }
                    let _ = a_in_tx.send(p);
                }
            });
            let side = |addr, out, inbound| {
                let ctl = Control::new();
                let c = ctl.clone();
                let thread = std::thread::spawn(move || stack::run_with(addr, 1280, out, inbound, &c).unwrap());
                Side { ctl, thread, cut: cut.clone() }
            };
            (side(A, a_out, a_in), side(B, b_out, b_in))
        }

        /// A local "relay" that takes an HTTP head, then answers each line
        /// with `tag` + the line.
        fn relay(tag: &'static str) -> SocketAddr {
            relay_heads(tag).0
        }

        /// `relay`, and the heads it received, as the mesh delivered them.
        fn relay_heads(tag: &'static str) -> (SocketAddr, Arc<std::sync::Mutex<Vec<String>>>) {
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = l.local_addr().unwrap();
            let heads = Arc::new(std::sync::Mutex::new(Vec::new()));
            let seen = heads.clone();
            std::thread::spawn(move || {
                for mut s in l.incoming().flatten() {
                    let seen = seen.clone();
                    std::thread::spawn(move || {
                        let mut head = Vec::new();
                        let mut byte = [0u8; 1];
                        while !head.ends_with(b"\r\n\r\n") {
                            match s.read(&mut byte) {
                                Ok(1) => head.push(byte[0]),
                                _ => return,
                            }
                        }
                        seen.lock().unwrap().push(String::from_utf8_lossy(&head).into_owned());
                        let mut buf = [0u8; 4096];
                        while let Ok(n) = s.read(&mut buf) {
                            if n == 0 {
                                break;
                            }
                            let mut reply = tag.as_bytes().to_vec();
                            reply.extend_from_slice(&buf[..n]);
                            if s.write_all(&reply).is_err() {
                                break;
                            }
                        }
                    });
                }
            });
            (addr, heads)
        }

        /// What `open` sends, and what the relay gets once the token is out.
        const UPGRADE: &str = "GET /{token} HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n";
        const SENT_HEAD: &str = "GET / HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n";

        fn token(r: &stack::Reader) -> String {
            r.url().rsplit('/').next().unwrap().to_string()
        }

        fn connect(r: stack::Reader) -> TcpStream {
            let s = TcpStream::connect(("127.0.0.1", r.port)).unwrap();
            s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
            s
        }

        /// A raw stream to the peer behind `r`, past the token check.
        fn open(r: stack::Reader) -> TcpStream {
            let mut s = connect(r);
            s.write_all(UPGRADE.replace("{token}", &token(&r)).as_bytes()).unwrap();
            s
        }

        fn ask(s: &mut TcpStream, msg: &str) -> std::io::Result<String> {
            s.write_all(msg.as_bytes())?;
            let mut buf = [0u8; 256];
            let n = s.read(&mut buf)?;
            if n == 0 {
                return Err(std::io::ErrorKind::UnexpectedEof.into());
            }
            Ok(String::from_utf8_lossy(&buf[..n]).into_owned())
        }

        fn wait_for(what: &str, f: impl Fn() -> bool) {
            let end = Instant::now() + Duration::from_secs(5);
            while !f() {
                assert!(Instant::now() < end, "timed out waiting for {what}");
                std::thread::sleep(Duration::from_millis(10));
            }
        }

        #[test]
        fn share_read_toggle_count_and_stop() {
            let (a, b) = pair();
            a.ctl.set_serve(Some(relay("A:")));
            b.ctl.set_serve(Some(relay("B:")));

            // Share and read at once: each side reads the other over one TUN.
            let to_b = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let to_a = b.ctl.connect_port(A, MESH_PORT).unwrap();
            assert_eq!(a.ctl.connect_port(B, MESH_PORT).unwrap(), to_b, "same peer, same port");
            let mut ab = open(to_b);
            let mut ba = open(to_a);
            assert_eq!(ask(&mut ab, "ping").unwrap(), "B:ping");
            assert_eq!(ask(&mut ba, "pong").unwrap(), "A:pong");

            let (ca, cb) = (&a.ctl.counters, &b.ctl.counters);
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);
            assert_eq!((get(&ca.read_total), get(&ca.served_total)), (1, 1));
            assert_eq!((get(&cb.read_total), get(&cb.served_total)), (1, 1));
            assert_eq!((get(&ca.read_open), get(&ca.served_open)), (1, 1));
            let h = SENT_HEAD.len() as u64;
            assert_eq!(get(&ca.read_tx), h + 4, "A sent the head and ping");
            assert_eq!(get(&cb.served_rx), h + 4, "B received the head and ping");
            assert_eq!(get(&cb.served_tx), 6, "B answered B:ping");
            assert_eq!(get(&ca.read_rx), 6, "A received B:ping");

            // B stops sharing: A's open read is cut, a new one is refused, and
            // B's own read of A carries on.
            b.ctl.set_serve(None);
            assert!(ask(&mut ab, "again").is_err(), "open connection survives sharing off");
            let mut refused = open(to_b);
            assert!(ask(&mut refused, "knock").is_err(), "new connection while sharing off");
            assert_eq!(ask(&mut ba, "still").unwrap(), "A:still");
            wait_for("B served_open = 0", || get(&cb.served_open) == 0);

            // Sharing back on, without restarting anything.
            b.ctl.set_serve(Some(relay("B2:")));
            let mut again = open(to_b);
            assert_eq!(ask(&mut again, "hi").unwrap(), "B2:hi");

            // Stop ends both threads and resets what is open.
            a.ctl.stop();
            b.ctl.stop();
            wait_for("stack threads to end", || a.thread.is_finished() && b.thread.is_finished());
            a.thread.join().unwrap();
            b.thread.join().unwrap();
            assert!(ask(&mut again, "gone").is_err(), "connection survives stop");
            assert_eq!(get(&ca.read_open) + get(&cb.served_open), 0);
        }

        #[test]
        fn the_total_cap_turns_sharing_off_until_it_is_turned_on_again() {
            let (a, b) = pair();
            // "B:ping" is 6 bytes back to the mesh: the second answer crosses 10.
            b.ctl.set_limits(stack::ServeLimits { total_bytes: 10, ..Default::default() });
            b.ctl.set_serve(Some(relay("B:")));
            let to_b = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let mut ab = open(to_b);
            assert_eq!(ask(&mut ab, "ping").unwrap(), "B:ping");
            assert!(!b.ctl.cap_reached(), "under the cap");
            // The answer that crosses the cap may be cut on its way.
            let _ = ask(&mut ab, "pong");
            wait_for("B to reach its cap", || b.ctl.cap_reached());
            assert!(ask(&mut ab, "more").is_err(), "open connection survives the cap");
            let mut late = open(to_b);
            assert!(ask(&mut late, "knock").is_err(), "new connection after the cap");

            // Turning sharing on again starts a new count.
            b.ctl.set_serve(Some(relay("B2:")));
            assert!(!b.ctl.cap_reached());
            let mut again = open(to_b);
            assert_eq!(ask(&mut again, "hi").unwrap(), "B2:hi");
        }

        #[test]
        fn one_visitor_over_its_bytes_is_cut_and_turned_away() {
            let (a, b) = pair();
            b.ctl.set_limits(stack::ServeLimits { per_peer_bytes: 10, ..Default::default() });
            b.ctl.set_serve(Some(relay("B:")));
            let to_b = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let mut ab = open(to_b);
            assert_eq!(ask(&mut ab, "ping").unwrap(), "B:ping");
            // The answer that crosses the cap may arrive before the cut.
            let _ = ask(&mut ab, "pong");
            assert!(ask(&mut ab, "more").is_err(), "a visitor over its cap keeps its connection");
            let mut late = open(to_b);
            assert!(ask(&mut late, "knock").is_err(), "a visitor over its cap gets a new connection");
            assert!(b.ctl.counters.served_refused.load(Ordering::Relaxed) >= 2);
            assert!(!b.ctl.cap_reached(), "one visitor's cap is not the total");
        }

        #[test]
        fn one_visitor_holds_only_so_many_connections() {
            let (a, b) = pair();
            b.ctl.set_limits(stack::ServeLimits { per_peer_open: 1, ..Default::default() });
            b.ctl.set_serve(Some(relay("B:")));
            let to_b = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let mut first = open(to_b);
            assert_eq!(ask(&mut first, "one").unwrap(), "B:one");
            let mut second = open(to_b);
            assert!(ask(&mut second, "two").is_err(), "a second connection past the cap");
            assert_eq!(ask(&mut first, "still").unwrap(), "B:still", "the first is untouched");
            drop(first);
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);
            wait_for("B served_open = 0", || get(&b.ctl.counters.served_open) == 0);
            let mut third = open(to_b);
            assert_eq!(ask(&mut third, "three").unwrap(), "B:three", "room again once one closes");
        }

        #[test]
        fn only_a_request_with_the_token_reaches_the_mesh() {
            let (a, b) = pair();
            let (addr, heads) = relay_heads("B:");
            b.ctl.set_serve(Some(addr));
            let r = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);
            let refused = |mut s: TcpStream| {
                let mut buf = [0u8; 64];
                assert!(matches!(s.read(&mut buf), Ok(0) | Err(_)), "closed unanswered");
            };

            // Another app on the phone: no token, a wrong one, or nothing at all.
            for head in ["GET / HTTP/1.1\r\n\r\n".to_string(), format!("GET /{} HTTP/1.1\r\n\r\n", "0".repeat(32))] {
                let mut s = connect(r);
                s.write_all(head.as_bytes()).unwrap();
                refused(s);
            }
            refused(connect(r)); // silent until the head timeout
            assert_eq!(get(&a.ctl.counters.read_total), 0, "nothing was dialled");

            // Squatters: idle connections past the budget push out the oldest,
            // so the app's own request still gets through.
            let squat: Vec<TcpStream> = (0..20).map(|_| connect(r)).collect();
            std::thread::sleep(Duration::from_millis(100));
            assert_eq!(get(&b.ctl.counters.served_total), 0);

            // The app, with the token: the relay sees a clean path, one request.
            let mut s = connect(r);
            let head = format!("GET /{}/abc HTTP/1.1\r\nHost: x\r\nConnection: keep-alive\r\n\r\n", token(&r));
            s.write_all(head.as_bytes()).unwrap();
            wait_for("the relay to get the head", || !heads.lock().unwrap().is_empty());
            assert_eq!(heads.lock().unwrap()[0], "GET /abc HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
            assert_eq!(get(&a.ctl.counters.read_total), 1);
            drop(squat);
            a.ctl.stop();
            b.ctl.stop();
        }

        #[test]
        fn a_connect_loop_does_not_push_out_the_app() {
            let (a, b) = pair();
            let (addr, heads) = relay_heads("B:");
            b.ctl.set_serve(Some(addr));
            let r = a.ctl.connect_port(B, MESH_PORT).unwrap();

            // Another app connecting as fast as it can, never sending a byte.
            let stop = Arc::new(AtomicBool::new(false));
            let flood = {
                let stop = stop.clone();
                std::thread::spawn(move || {
                    let mut held = Vec::new();
                    while !stop.load(Ordering::Relaxed) {
                        if let Ok(s) = TcpStream::connect(("127.0.0.1", r.port)) {
                            held.push(s);
                        }
                    }
                })
            };
            std::thread::sleep(Duration::from_millis(200));

            // The app's one request still gets through.
            let mut s = connect(r);
            s.write_all(format!("GET /{}/abc HTTP/1.1\r\n\r\n", token(&r)).as_bytes()).unwrap();
            let end = Instant::now() + Duration::from_secs(5);
            while heads.lock().unwrap().is_empty() {
                assert!(Instant::now() < end, "the app was locked out by a connect loop");
                std::thread::sleep(Duration::from_millis(10));
            }
            stop.store(true, Ordering::Relaxed);
            flood.join().unwrap();
            a.ctl.stop();
            b.ctl.stop();
        }

        #[test]
        fn read_of_a_silent_peer_gives_up() {
            let (a, b) = pair();
            // Nothing answers for this address: B's stack drops what is not its own.
            let nobody = a.ctl.connect_port(Ipv6Addr::new(0xfd00, 0, 0, 0, 0, 0, 0, 0xc), MESH_PORT).unwrap();
            let mut s = open(nobody);
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);
            wait_for("the read to open", || get(&a.ctl.counters.read_open) == 1);
            assert!(ask(&mut s, "anyone?").is_err(), "a read to nobody must fail");
            wait_for("read_open back to 0", || get(&a.ctl.counters.read_open) == 0);

            // An answered read idles past the connect timeout without being cut.
            b.ctl.set_serve(Some(relay("B:")));
            let mut ok = open(a.ctl.connect_port(B, MESH_PORT).unwrap());
            assert_eq!(ask(&mut ok, "one").unwrap(), "B:one");
            std::thread::sleep(Duration::from_millis(1500));
            assert_eq!(ask(&mut ok, "two").unwrap(), "B:two");
            a.ctl.stop();
            b.ctl.stop();
        }

        /// What the door answers a GET that asks to be told (`X-Nvfips-Attempt`).
        fn attempt(r: stack::Reader, value: &str) -> String {
            let mut s = connect(r);
            s.write_all(format!("GET /{}/ HTTP/1.1\r\nX-Nvfips-Attempt: {value}\r\n\r\n", token(&r)).as_bytes()).unwrap();
            let mut got = Vec::new();
            let _ = s.read_to_end(&mut got);
            String::from_utf8_lossy(&got).into_owned()
        }

        #[test]
        fn each_port_has_its_own_door_and_a_vault_answers_on_80_only() {
            let (a, b) = pair();
            b.ctl.set_serve(Some(relay("B:")));
            let p80 = a.ctl.connect_port(B, MESH_PORT).unwrap();
            let p8080 = a.ctl.connect_port(B, 8080).unwrap();
            assert_eq!(a.ctl.connect_port(B, 8080).unwrap(), p8080, "same port, same door");
            assert_ne!(p80.port, p8080.port);
            assert_ne!(token(&p80), token(&p8080));
            assert_eq!(ask(&mut open(p80), "x").unwrap(), "B:x");
            assert!(ask(&mut open(p8080), "x").is_err(), "nothing listens on 8080");
            // One port's token opens no other port.
            let mut s = connect(p80);
            s.write_all(UPGRADE.replace("{token}", &token(&p8080)).as_bytes()).unwrap();
            assert!(ask(&mut s, "x").is_err());

            a.ctl.close_connect(B, 8080);
            wait_for("8080's door to shut", || TcpStream::connect(("127.0.0.1", p8080.port)).is_err());
            assert_eq!(ask(&mut open(p80), "y").unwrap(), "B:y", "80 stays open");
            a.ctl.stop();
            b.ctl.stop();
        }

        #[test]
        fn a_request_that_never_left_is_said_and_one_that_left_is_not() {
            let (a, b) = pair();
            let said = |got: &str, v: &str| got.starts_with("HTTP/1.1 504 ") && got.contains(&format!("X-Nvfips-Not-Connected: {v}\r\n"));
            let b8080 = a.ctl.connect_port(B, 8080).unwrap();
            // Refused, then no answer at all.
            assert!(said(&attempt(b8080, "one"), "one"));
            a.cut.store(true, Ordering::Relaxed);
            assert!(said(&attempt(b8080, "two"), "two"));
            a.cut.store(false, Ordering::Relaxed);
            // Not asked: a reset, as ever.
            let mut s = open(b8080);
            assert!(ask(&mut s, "x").is_err());

            // Connected, then cut before any answer: the site has the request
            // (without the marker), so nothing is said.
            let l = TcpListener::bind("127.0.0.1:0").unwrap();
            b.ctl.set_serve(Some(l.local_addr().unwrap()));
            let site = std::thread::spawn(move || {
                let (mut s, _) = l.accept().unwrap();
                let mut buf = [0u8; 512];
                let n = s.read(&mut buf).unwrap();
                String::from_utf8_lossy(&buf[..n]).into_owned()
            });
            assert_eq!(attempt(a.ctl.connect_port(B, MESH_PORT).unwrap(), "three"), "");
            assert_eq!(site.join().unwrap(), "GET / HTTP/1.1\r\nConnection: close\r\n\r\n");
            a.ctl.stop();
            b.ctl.stop();
        }

        #[test]
        fn a_friend_who_vanishes_is_let_go() {
            let (a, b) = pair();
            b.ctl.set_serve(Some(relay("B:")));
            let mut s = open(a.ctl.connect_port(B, MESH_PORT).unwrap());
            assert_eq!(ask(&mut s, "hi").unwrap(), "B:hi");
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);

            // Idle but alive: keep-alive answers, nothing is cut.
            std::thread::sleep(Duration::from_secs(4));
            assert_eq!(ask(&mut s, "still").unwrap(), "B:still");

            // The path goes silent, with no FIN or RST: both ends give up.
            a.cut.store(true, Ordering::Relaxed);
            let end = Instant::now() + Duration::from_secs(10);
            while get(&a.ctl.counters.read_open) + get(&b.ctl.counters.served_open) > 0 {
                assert!(Instant::now() < end, "a vanished friend holds the splice open");
                std::thread::sleep(Duration::from_millis(50));
            }
            a.ctl.stop();
            b.ctl.stop();
        }

        #[test]
        fn a_relay_that_is_down_costs_nothing() {
            let (a, b) = pair();
            // Nothing listens on the forward port.
            let dead = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap();
            b.ctl.set_serve(Some(dead));
            let to_b = a.ctl.connect_port(B, MESH_PORT).unwrap();
            for _ in 0..3 {
                assert!(ask(&mut open(to_b), "x").is_err());
            }
            let get = |x: &std::sync::atomic::AtomicU64| x.load(Ordering::Relaxed);
            assert_eq!(get(&b.ctl.counters.served_total), 0);
            wait_for("only the armed listeners to be left", || b.ctl.socket_count() == 4);
            a.ctl.stop();
            b.ctl.stop();
        }
    }
}
