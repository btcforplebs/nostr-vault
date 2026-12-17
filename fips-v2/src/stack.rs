//! Userspace TCP/IP over the FIPS app-owned TUN channels.
//!
//! smoltcp terminates the mesh IPv6 packets; each mesh TCP connection is
//! spliced to an ordinary localhost TCP stream, so an unmodified relay or
//! WebSocket client sits on either end.

use anyhow::{Context, Result};
use fips::ipv6tun::tun::TunOutboundTx;
use smoltcp::iface::{Config, Interface, SocketHandle, SocketSet};
use smoltcp::phy::{Device, DeviceCapabilities, Medium, RxToken, TxToken};
use smoltcp::socket::tcp;
use smoltcp::time::Instant;
use smoltcp::wire::{HardwareAddress, IpAddress, IpCidr};
use std::collections::{HashMap, VecDeque};
use std::io::{ErrorKind, Read, Write};
use std::net::{Ipv6Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use crate::MESH_PORT;

pub enum Mode {
    /// Accept mesh connections on MESH_PORT, splice each to `forward`.
    Serve { forward: SocketAddr },
    /// Accept local connections on `listen`, splice each to `peer`:MESH_PORT.
    Connect { listen: SocketAddr, peer: Ipv6Addr },
}

/// Which side opened a splice: a peer reading our vault, or us reading theirs.
#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Served,
    Read,
}

/// A secret in the path of every read through a connect listener. Loopback
/// TCP is not per-app, so without it any process on the phone could read a
/// friend's vault through our listener, as us.
pub type Token = [u8; 16];

pub fn new_token() -> Result<Token> {
    let mut t = [0u8; 16];
    getrandom::fill(&mut t).map_err(|e| anyhow::anyhow!("random token: {e}"))?;
    Ok(t)
}

fn token_hex(t: &Token) -> String {
    t.iter().map(|b| format!("{b:02x}")).collect()
}

/// A connect listener: where it listens, and what a request must carry.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Reader {
    pub port: u16,
    token: Option<Token>,
}

impl Reader {
    /// What a client puts in front of the path: `http://127.0.0.1:<port>/<token>`.
    pub fn url(&self) -> String {
        match &self.token {
            Some(t) => format!("http://127.0.0.1:{}/{}", self.port, token_hex(t)),
            None => format!("http://127.0.0.1:{}", self.port),
        }
    }
}

struct Connect {
    listener: TcpListener,
    peer: Ipv6Addr,
    /// The far port: MESH_PORT for a vault, the signer's port for a
    /// FIPS-only NIP-46 signer (`connect_port_to`).
    port: u16,
    /// `None` splices whatever connects (the probe's explicit --listen).
    token: Option<Token>,
}

/// Live counters, readable from any thread while the stack runs.
#[derive(Default)]
pub struct Counters {
    pub served_open: AtomicU64,
    pub served_total: AtomicU64,
    /// Bytes from the mesh into the local relay, and back out to the mesh.
    pub served_rx: AtomicU64,
    pub served_tx: AtomicU64,
    pub read_open: AtomicU64,
    pub read_total: AtomicU64,
    /// Bytes from friends' vaults, and requests sent to them.
    pub read_rx: AtomicU64,
    pub read_tx: AtomicU64,
    /// Mesh connections turned away or cut by a `ServeLimits` cap.
    pub served_refused: AtomicU64,
}

/// Caps on what the mesh may pull while sharing, counted from the moment
/// sharing is turned on. Zero means no cap.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ServeLimits {
    /// Bytes sent to the mesh, all visitors together. Reaching it turns
    /// sharing off (`Control::cap_reached`) until it is turned on again.
    pub total_bytes: u64,
    /// Bytes sent to one visitor. Past it, that visitor is cut and turned away.
    pub per_peer_bytes: u64,
    /// Connections one visitor may hold open at once.
    pub per_peer_open: usize,
}

/// Runtime control of a running stack. Shared with the thread that drives it.
#[derive(Default)]
pub struct Control {
    /// Where mesh :MESH_PORT connections go. `None` refuses them, and turning
    /// it off cuts the connections already being served.
    serve: Mutex<Option<SocketAddr>>,
    /// Bumped by each `set_serve`; the stack copies it once the change is live.
    serve_gen: AtomicU64,
    serve_applied: AtomicU64,
    /// Connect listeners not yet picked up by the stack.
    new_connects: Mutex<Vec<Connect>>,
    /// Listener per peer, so a second ask for the same peer reuses it.
    connect_ports: Mutex<HashMap<(Ipv6Addr, u16), Reader>>,
    /// Loopback ports whose listener the stack should drop (`close_connect`).
    closed_connects: Mutex<Vec<u16>>,
    stop: AtomicBool,
    limits: Mutex<ServeLimits>,
    /// Sharing was turned off by `ServeLimits::total_bytes`. Cleared by the
    /// next `set_serve`.
    cap_reached: AtomicBool,
    /// Sockets the stack holds, listeners included; a leak shows up here.
    sockets: AtomicU64,
    /// Peers a read's SYN went unanswered to for [`STALL_AFTER`], oldest
    /// first, for the embedder to end their session ([`Self::take_stalled`]).
    stalled: Mutex<Vec<Ipv6Addr>>,
    pub counters: Counters,
    /// Tests: the stack panics at its next turn.
    #[cfg(test)]
    panic_next: AtomicBool,
}

impl Control {
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Returns once the running stack listens (or has cut and stopped
    /// listening), so a friend dialling right after sharing is turned on is
    /// not reset. Waits at most 2 s; false if the stack never applied it (it
    /// is not running).
    pub fn set_serve(&self, forward: Option<SocketAddr>) -> bool {
        let want = {
            let mut serve = self.serve.lock().unwrap();
            *serve = forward;
            self.cap_reached.store(false, Ordering::SeqCst);
            self.serve_gen.fetch_add(1, Ordering::SeqCst) + 1
        };
        let end = std::time::Instant::now() + Duration::from_secs(2);
        while self.serve_applied.load(Ordering::SeqCst) < want
            && !self.stop.load(Ordering::SeqCst)
            && std::time::Instant::now() < end
        {
            std::thread::sleep(Duration::from_millis(1));
        }
        self.serve_applied.load(Ordering::SeqCst) >= want
    }

    /// Peers a read's SYN has gone unanswered to for [`STALL_AFTER`] since the
    /// last call: each at most once per [`STALL_EVERY`]. A peer whose node
    /// restarted no longer holds the session and drops what is sent on it
    /// without a word, so the embedder ends the session (the node's
    /// `reset_session`) and the read's next SYN opens a fresh one.
    pub fn take_stalled(&self) -> Vec<Ipv6Addr> {
        std::mem::take(&mut *self.stalled.lock().unwrap())
    }

    /// The forward and the generation it belongs to, read together.
    fn serve_now(&self) -> (Option<SocketAddr>, u64) {
        let serve = self.serve.lock().unwrap();
        (*serve, self.serve_gen.load(Ordering::SeqCst))
    }

    /// Splice connections accepted on `listener` to `peer`:MESH_PORT. With a
    /// token, only HTTP requests whose path starts with it are spliced.
    pub fn add_connect(&self, listener: TcpListener, peer: Ipv6Addr, token: Option<Token>) -> Result<Reader> {
        self.add_connect_to(listener, peer, MESH_PORT, token)
    }

    /// As [`Self::add_connect`], to `peer`:`port`.
    pub fn add_connect_to(&self, listener: TcpListener, peer: Ipv6Addr, port: u16, token: Option<Token>) -> Result<Reader> {
        anyhow::ensure!(port != 0, "far port 0");
        listener.set_nonblocking(true)?;
        let reader = Reader { port: listener.local_addr()?.port(), token };
        self.connect_ports.lock().unwrap().insert((peer, port), reader);
        self.new_connects.lock().unwrap().push(Connect { listener, peer, port, token });
        Ok(reader)
    }

    /// A loopback listener that reaches `peer`:MESH_PORT, opening one (with a
    /// fresh token) if needed.
    pub fn connect_port(&self, peer: Ipv6Addr) -> Result<Reader> {
        self.connect_port_to(peer, MESH_PORT)
    }

    /// A loopback listener that reaches `peer`:`port` (a FIPS-only signer's
    /// door), opening one (with a fresh token) if needed. Same token rule.
    pub fn connect_port_to(&self, peer: Ipv6Addr, port: u16) -> Result<Reader> {
        if let Some(reader) = self.connect_ports.lock().unwrap().get(&(peer, port)) {
            return Ok(*reader);
        }
        let listener = TcpListener::bind(("127.0.0.1", 0)).context("bind loopback")?;
        self.add_connect_to(listener, peer, port, Some(new_token()?))
    }

    /// Stop listening for `peer`, every far port. Connections already
    /// spliced keep running; a later `connect_port` opens a fresh listener.
    pub fn close_connect(&self, peer: Ipv6Addr) {
        let mut ports = self.connect_ports.lock().unwrap();
        let gone: Vec<(Ipv6Addr, u16)> = ports.keys().filter(|(a, _)| *a == peer).copied().collect();
        for key in gone {
            if let Some(reader) = ports.remove(&key) {
                self.closed_connects.lock().unwrap().push(reader.port);
            }
        }
    }

    /// (peer, local listener port) for every open connect listener.
    pub fn connect_ports(&self) -> Vec<(Ipv6Addr, u16)> {
        self.connect_ports.lock().unwrap().iter().map(|((a, _), r)| (*a, r.port)).collect()
    }

    pub fn socket_count(&self) -> u64 {
        self.sockets.load(Ordering::Relaxed)
    }

    /// The stack died with everything it held: its loopback listeners went
    /// with it. Each one is bound again on the same port with the same token,
    /// so a base URL handed out before (the relay's Mac link, a copy) still
    /// works; one whose port was taken meanwhile is dropped, and the next
    /// `connect_port` opens a fresh one.
    fn after_panic(&self) {
        self.sockets.store(0, Ordering::Relaxed);
        self.counters.served_open.store(0, Ordering::Relaxed);
        self.counters.read_open.store(0, Ordering::Relaxed);
        self.closed_connects.lock().unwrap().clear();
        let mut pending = self.new_connects.lock().unwrap();
        let waiting: Vec<u16> =
            pending.iter().filter_map(|c| c.listener.local_addr().ok().map(|a| a.port())).collect();
        self.connect_ports.lock().unwrap().retain(|&(peer, port), reader| {
            if waiting.contains(&reader.port) {
                return true;
            }
            let Ok(listener) = TcpListener::bind(("127.0.0.1", reader.port)) else { return false };
            if listener.set_nonblocking(true).is_err() {
                return false;
            }
            pending.push(Connect { listener, peer, port, token: reader.token });
            true
        });
    }

    /// Ends `run`: every connection is reset and the thread returns.
    pub fn stop(&self) {
        self.stop.store(true, Ordering::SeqCst);
    }

    /// Takes effect at once, on connections already open too.
    pub fn set_limits(&self, limits: ServeLimits) {
        *self.limits.lock().unwrap() = limits;
    }

    pub fn limits(&self) -> ServeLimits {
        *self.limits.lock().unwrap()
    }

    /// True once the total cap has turned sharing off.
    pub fn cap_reached(&self) -> bool {
        self.cap_reached.load(Ordering::SeqCst)
    }
}

struct ChannelDevice {
    to_mesh: TunOutboundTx,
    from_mesh: Receiver<Vec<u8>>,
    mtu: usize,
    rx_queue: VecDeque<Vec<u8>>,
    syns: SynSeen,
}

/// One SYN's copies. The mesh holds SYNs while it finds a route and then
/// lets them all go, and a slow path makes the client resend: the same SYN
/// (same source, ports and sequence number) arrives two or three times.
/// smoltcp hands a SYN to the first socket that accepts it, and a listener
/// armed after the first copy can sit in a lower slot than the flow's own
/// socket: it answers the copy with a second SYN-ACK and resets the client's
/// ACK, so the client's connection is reset (seen on Clave FIPS's FIPS Node,
/// which serves the same way). Only the first copy goes in; the flow's
/// socket drops a copy itself anyway. A new connection has a new sequence
/// number, so it is never taken for a copy.
#[derive(Default)]
struct SynSeen(VecDeque<([u8; 40], std::time::Instant)>);

/// How long a SYN's copies are dropped: past any client's connect timeout.
const SYN_COPY_WINDOW: Duration = Duration::from_secs(120);
/// First SYNs remembered at once; past it the oldest is forgotten.
const SYN_SEEN_MAX: usize = 1024;

impl SynSeen {
    /// `pkt` (IPv6, from the mesh) is a copy of a SYN already let in.
    fn is_copy(&mut self, pkt: &[u8], now: std::time::Instant) -> bool {
        // TCP with no extension headers, SYN alone (no ACK or RST).
        if pkt.len() < 60 || pkt[6] != 6 || pkt[53] & 0x16 != 0x02 {
            return false;
        }
        // Source address, both ports and the sequence number.
        let mut key = [0u8; 40];
        key[..16].copy_from_slice(&pkt[8..24]);
        key[16..24].copy_from_slice(&pkt[40..48]);
        key[24..40].copy_from_slice(&pkt[24..40]);
        while self.0.front().is_some_and(|(_, at)| now.duration_since(*at) > SYN_COPY_WINDOW) {
            self.0.pop_front();
        }
        if self.0.iter().any(|(k, _)| *k == key) {
            return true;
        }
        if self.0.len() >= SYN_SEEN_MAX {
            self.0.pop_front();
        }
        self.0.push_back((key, now));
        false
    }
}

struct Rx(Vec<u8>);

/// FIPSV2_PKTLOG=1 prints one line per IPv6/TCP packet crossing the device.
fn pktlog(dir: &str, pkt: &[u8]) {
    if std::env::var_os("FIPSV2_PKTLOG").is_none() || pkt.len() < 40 {
        return;
    }
    let src = Ipv6Addr::from(<[u8; 16]>::try_from(&pkt[8..24]).unwrap());
    let dst = Ipv6Addr::from(<[u8; 16]>::try_from(&pkt[24..40]).unwrap());
    let (nh, t) = (pkt[6], &pkt[40..]);
    if nh == 6 && t.len() >= 14 {
        let sp = u16::from_be_bytes([t[0], t[1]]);
        let dp = u16::from_be_bytes([t[2], t[3]]);
        eprintln!("pkt {dir} {src}:{sp} -> {dst}:{dp} flags={:#04x} len={}", t[13], pkt.len());
    } else {
        eprintln!("pkt {dir} {src} -> {dst} nh={nh} len={}", pkt.len());
    }
}
struct Tx<'a>(&'a TunOutboundTx);

impl RxToken for Rx {
    fn consume<R, F: FnOnce(&[u8]) -> R>(self, f: F) -> R {
        f(&self.0)
    }
}

impl TxToken for Tx<'_> {
    fn consume<R, F: FnOnce(&mut [u8]) -> R>(self, len: usize, f: F) -> R {
        let mut buf = vec![0u8; len];
        let r = f(&mut buf);
        pktlog("out", &buf);
        // Block (this is a plain thread, not a tokio worker): dropping on a
        // full queue cost ~7x throughput in retransmit timeouts.
        let _ = self.0.blocking_send(buf);
        r
    }
}

impl Device for ChannelDevice {
    type RxToken<'a> = Rx;
    type TxToken<'a> = Tx<'a>;

    fn receive(&mut self, _: Instant) -> Option<(Rx, Tx<'_>)> {
        let now = std::time::Instant::now();
        while let Ok(pkt) = self.from_mesh.try_recv() {
            if !self.syns.is_copy(&pkt, now) {
                self.rx_queue.push_back(pkt);
            }
        }
        let pkt = self.rx_queue.pop_front()?;
        pktlog("in ", &pkt);
        Some((Rx(pkt), Tx(&self.to_mesh)))
    }

    fn transmit(&mut self, _: Instant) -> Option<Tx<'_>> {
        Some(Tx(&self.to_mesh))
    }

    fn capabilities(&self) -> DeviceCapabilities {
        let mut caps = DeviceCapabilities::default();
        caps.medium = Medium::Ip;
        // MSS follows from this, which is the clamping FIPS asks an
        // app-owned TUN to do.
        caps.max_transmission_unit = self.mtu;
        caps
    }
}

struct Splice {
    handle: SocketHandle,
    stream: TcpStream,
    kind: Kind,
    /// mesh -> local bytes the local stream has not accepted yet.
    pending: Vec<u8>,
    /// local -> mesh bytes read before the splice existed (a checked request
    /// head), sent ahead of anything else.
    head: Vec<u8>,
    local_eof: bool,
    local_shut: bool,
    /// The visitor, for a served splice (its caps are counted per address).
    remote: Option<IpAddress>,
    /// Over a cap: cut after this poll.
    over: bool,
    /// When the splice began: a read still in SYN-SENT past [`STALL_AFTER`]
    /// is reported once ([`Control::take_stalled`]).
    opened: std::time::Instant,
    stall_noted: bool,
}

impl Splice {
    fn new(handle: SocketHandle, stream: TcpStream, kind: Kind) -> Self {
        Self {
            handle,
            stream,
            kind,
            pending: Vec::new(),
            head: Vec::new(),
            local_eof: false,
            local_shut: false,
            remote: None,
            over: false,
            opened: std::time::Instant::now(),
            stall_noted: false,
        }
    }
}

/// A local connection whose request head is still arriving.
struct Gate {
    stream: TcpStream,
    peer: Ipv6Addr,
    /// The far port the read goes to.
    far: u16,
    token: Token,
    /// The listener it came through, for its budget and its close.
    port: u16,
    buf: Vec<u8>,
    /// Where the search for the head's end resumes (no rescan per read).
    scanned: usize,
    /// Read at least once. Only a gate that was read and had sent nothing may
    /// be evicted; a fresh one has not had its chance yet.
    pumped: bool,
    until: std::time::Instant,
}

/// The most a request head may take, in bytes and in time, before the
/// connection is dropped unspliced.
const HEAD_MAX: usize = 8 * 1024;
const HEAD_TIMEOUT: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 5 });
/// Local connections waiting on their head, per listener and in all. Past
/// either, the oldest one that was read and had sent nothing goes: the app's
/// own head arrives at once, so a connection still silent is the likeliest
/// squatter. If none qualifies the newcomer is refused, so a connect loop
/// cannot push the app's fresh connection out before it is read.
const GATES_PER_LISTENER: usize = 8;
const GATES_MAX: usize = 64;

/// What goes to the mesh for `buf`: `None` until the head is complete,
/// `Some(Err)` to refuse, `Some(Ok(bytes))` to splice. The request line must
/// be `<method> /<token>[/...|?...] <version>`; the token is removed from the
/// path. Every request gets `Connection: close` (its own Connection and
/// Keep-Alive headers dropped), so a reused connection cannot send a second
/// request past the check. The one exception is a WebSocket upgrade
/// (`Upgrade: websocket` and `Connection: ...upgrade...`), left as is, since
/// no HTTP follows its 101. The end of the head is searched from `from`.
fn check_head(buf: &[u8], from: usize, token: &Token) -> Option<std::result::Result<Vec<u8>, &'static str>> {
    let Some(end) = buf[from.min(buf.len())..].windows(4).position(|w| w == b"\r\n\r\n").map(|p| p + from) else {
        return (buf.len() > HEAD_MAX).then_some(Err("head too long"));
    };
    if end > HEAD_MAX {
        return Some(Err("head too long"));
    }
    let head = &buf[..end];
    let rest = &buf[end + 4..];
    let mut lines = head.split(|&b| b == b'\n').map(|l| l.strip_suffix(b"\r").unwrap_or(l));
    let line = lines.next().unwrap_or_default();
    let mut parts = line.splitn(3, |&b| b == b' ');
    let (Some(method), Some(target), Some(version)) = (parts.next(), parts.next(), parts.next()) else {
        return Some(Err("not a request line"));
    };
    let want = token_hex(token);
    let Some(given) = target.strip_prefix(b"/").and_then(|t| t.get(..want.len())) else {
        return Some(Err("no token"));
    };
    // Constant time: the token is the only secret here.
    let diff = given.iter().zip(want.as_bytes()).fold(0u8, |d, (a, b)| d | (a ^ b));
    if diff != 0 {
        return Some(Err("wrong token"));
    }
    let after = &target[1 + want.len()..];
    let path = match after.first() {
        None => b"/".to_vec(),
        Some(b'/') => after.to_vec(),
        Some(b'?') => [b"/".as_slice(), after].concat(),
        Some(_) => return Some(Err("wrong token")),
    };
    let headers: Vec<&[u8]> = lines.collect();
    let name_is = |h: &[u8], n: &str| {
        h.split(|&b| b == b':').next().is_some_and(|k| k.trim_ascii().eq_ignore_ascii_case(n.as_bytes()))
    };
    // The value, split on commas, has `want` as one of its tokens.
    let lists = |h: &[u8], want: &str| {
        h.splitn(2, |&b| b == b':')
            .nth(1)
            .is_some_and(|v| v.split(|&b| b == b',').any(|t| t.trim_ascii().eq_ignore_ascii_case(want.as_bytes())))
    };
    let upgrade = headers.iter().any(|h| name_is(h, "upgrade") && lists(h, "websocket"))
        && headers.iter().any(|h| name_is(h, "connection") && lists(h, "upgrade"));
    let mut out = Vec::with_capacity(buf.len() + 19);
    let line: [&[u8]; 6] = [method, b" ", &path, b" ", version, b"\r\n"];
    for part in line {
        out.extend_from_slice(part);
    }
    for h in headers {
        if !upgrade && (name_is(h, "connection") || name_is(h, "keep-alive")) {
            continue;
        }
        out.extend_from_slice(h);
        out.extend_from_slice(b"\r\n");
    }
    if !upgrade {
        out.extend_from_slice(b"Connection: close\r\n");
    }
    out.extend_from_slice(b"\r\n");
    out.extend_from_slice(rest);
    Some(Ok(out))
}

/// How long a read waits for a friend to answer before the local client is
/// reset. Without it a SYN to an offline friend retries forever and the
/// splice never ends.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 20 });
/// Keep-alive probes an idle connection; one that hears nothing back for
/// IDLE_TIMEOUT is reset, so a friend who vanishes without a FIN or RST does
/// not hold a splice open. Keep-alive only probes; the timeout does the cut.
const KEEP_ALIVE: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 20 });
const IDLE_TIMEOUT: Duration = Duration::from_secs(if cfg!(test) { 3 } else { 60 });

/// A local stream ready to splice: non-blocking, no Nagle.
fn local_ready(stream: &TcpStream) -> std::io::Result<()> {
    stream.set_nonblocking(true)?;
    stream.set_nodelay(true)
}

/// How long a read's SYN goes unanswered before its peer is reported as
/// stalled. Past the first SYN retry on a slow path (~1 s RTT), well short of
/// [`CONNECT_TIMEOUT`], so the same read still connects once the session is
/// fresh. The node leaves a session still opening alone, so a first dial
/// that waits on discovery is not set back.
const STALL_AFTER: Duration = Duration::from_millis(if cfg!(test) { 300 } else { 3_000 });
/// A peer is reported at most this often, however many reads stall on it.
const STALL_EVERY: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 15 });

fn new_socket() -> tcp::Socket<'static> {
    let mut s = tcp::Socket::new(
        tcp::SocketBuffer::new(vec![0; 256 * 1024]),
        tcp::SocketBuffer::new(vec![0; 256 * 1024]),
    );
    s.set_nagle_enabled(false);
    s.set_keep_alive(Some(KEEP_ALIVE.into()));
    s.set_timeout(Some(IDLE_TIMEOUT.into()));
    s
}

/// Run one mode until the process ends (the probe binary).
pub fn run(
    my_addr: Ipv6Addr,
    mtu: usize,
    to_mesh: TunOutboundTx,
    from_mesh: Receiver<Vec<u8>>,
    mode: Mode,
) -> Result<()> {
    let ctl = Control::new();
    match mode {
        Mode::Serve { forward } => {
            println!("serving mesh [{my_addr}]:{MESH_PORT} -> {forward}");
            *ctl.serve.lock().unwrap() = Some(forward);
        }
        Mode::Connect { listen, peer } => {
            let l = TcpListener::bind(listen).with_context(|| format!("bind {listen}"))?;
            println!("listening on {listen} -> peer [..]:{MESH_PORT}");
            ctl.add_connect(l, peer, None)?;
        }
    }
    run_with(my_addr, mtu, to_mesh, from_mesh, &ctl)
}

/// Why a new mesh connection is turned away, if it is. No address means no
/// per-visitor accounting, so it is turned away too.
fn admit(
    limits: &ServeLimits,
    peer_tx: &HashMap<IpAddress, u64>,
    splices: &[Splice],
    addr: Option<IpAddress>,
) -> Option<&'static str> {
    match addr {
        Some(a) => refuse(limits, peer_tx, splices, a),
        None => Some("no remote address"),
    }
}

/// Why a new connection from `addr` is turned away, if it is.
fn refuse(
    limits: &ServeLimits,
    peer_tx: &HashMap<IpAddress, u64>,
    splices: &[Splice],
    addr: IpAddress,
) -> Option<&'static str> {
    if limits.per_peer_bytes > 0 && peer_tx.get(&addr).copied().unwrap_or(0) >= limits.per_peer_bytes {
        return Some("over its byte cap");
    }
    let open = splices.iter().filter(|sp| sp.kind == Kind::Served && sp.remote == Some(addr)).count();
    if limits.per_peer_open > 0 && open >= limits.per_peer_open {
        return Some("too many open");
    }
    None
}

/// Serve and connect on one TUN, as `ctl` says, until `ctl.stop()`.
pub fn run_with(
    my_addr: Ipv6Addr,
    mtu: usize,
    to_mesh: TunOutboundTx,
    from_mesh: Receiver<Vec<u8>>,
    ctl: &Control,
) -> Result<()> {
    let mut dev = ChannelDevice { to_mesh, from_mesh, mtu, rx_queue: VecDeque::new(), syns: SynSeen::default() };
    // A panic in the stack (smoltcp 0.12's sequence underflow, LogePad
    // 2026-11-05) used to end this thread and leave the mesh dead until the
    // app restarted. Now the stack starts over on the same channels.
    let mut restarts: u64 = 0;
    loop {
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run_once(&mut dev, my_addr, ctl))) {
            Ok(done) => return done,
            Err(_) if ctl.stop.load(Ordering::SeqCst) => return Ok(()),
            Err(_) => {
                restarts += 1;
                eprintln!("fips stack panicked, starting it again (restart {restarts})");
                ctl.after_panic();
                // A stack that panics at once every time must not spin.
                std::thread::sleep(Duration::from_millis((100 * restarts).min(5_000)));
            }
        }
    }
}

fn run_once(dev: &mut ChannelDevice, my_addr: Ipv6Addr, ctl: &Control) -> Result<()> {
    let mut iface = Interface::new(Config::new(HardwareAddress::Ip), dev, Instant::now());
    iface.update_ip_addrs(|a| {
        // /8 makes all of fd::/8 on-link; Medium::Ip has no neighbour step.
        let _ = a.push(IpCidr::new(IpAddress::Ipv6(my_addr), 8));
    });

    let mut sockets = SocketSet::new(vec![]);
    let mut listeners: Vec<SocketHandle> = Vec::new();
    let mut connects: Vec<Connect> = Vec::new();
    let mut gates: Vec<Gate> = Vec::new();
    let mut splices: Vec<Splice> = Vec::new();
    // Aborted sockets, kept for one poll so their RST goes out.
    let mut dying: Vec<SocketHandle> = Vec::new();
    let mut next_port: u16 = 49152;
    let c = &ctl.counters;
    // What this sharing session has sent, in all and per visitor. A session is
    // one serve generation: `set_serve` starts a new one.
    let mut session_gen = u64::MAX;
    let mut session_tx: u64 = 0;
    let mut peer_tx: HashMap<IpAddress, u64> = HashMap::new();
    // When each peer was last reported stalled ([`STALL_EVERY`]).
    let mut stall_noted_at: HashMap<Ipv6Addr, std::time::Instant> = HashMap::new();
    let mut capped_gen: Option<u64> = None;

    let mut buf = vec![0u8; 64 * 1024];
    loop {
        #[cfg(test)]
        if ctl.panic_next.swap(false, Ordering::SeqCst) {
            panic!("test: the stack dies");
        }
        let stopping = ctl.stop.load(Ordering::SeqCst);
        let (serve, generation) = ctl.serve_now();
        if generation != session_gen {
            session_gen = generation;
            session_tx = 0;
            peer_tx.clear();
        }
        let limits = ctl.limits();
        let serve = if stopping || capped_gen == Some(generation) { None } else { serve };

        if serve.is_none() {
            // Sharing off: stop listening, and cut what is being served.
            for h in listeners.drain(..) {
                sockets.get_mut::<tcp::Socket>(h).abort();
                dying.push(h);
            }
            splices.retain(|sp| {
                if sp.kind != Kind::Served && !stopping {
                    return true;
                }
                sockets.get_mut::<tcp::Socket>(sp.handle).abort();
                let _ = socket2::SockRef::from(&sp.stream).set_linger(Some(Duration::ZERO));
                dying.push(sp.handle);
                false
            });
        }
        if serve.is_some() {
            // Keep a few listeners armed; smoltcp listens one-per-socket.
            // Armed before the poll, so a SYN in this poll finds one.
            while listeners.len() < 4 {
                let mut s = new_socket();
                s.listen(MESH_PORT)?;
                listeners.push(sockets.add(s));
            }
        }
        ctl.serve_applied.store(generation, Ordering::SeqCst);
        if stopping {
            connects.clear();
            gates.clear();
            ctl.connect_ports.lock().unwrap().clear();
        } else {
            // By port, not peer: a peer closed and reopened before this poll
            // drops only its old listener.
            connects.append(&mut ctl.new_connects.lock().unwrap());
            let closed = std::mem::take(&mut *ctl.closed_connects.lock().unwrap());
            if !closed.is_empty() {
                connects.retain(|c| {
                    c.listener.local_addr().is_ok_and(|a| !closed.contains(&a.port()))
                });
                // A closed listener's waiting connections go with it.
                gates.retain(|g| !closed.contains(&g.port));
            }
        }

        let now = Instant::now();
        iface.poll(now, dev, &mut sockets);
        for h in dying.drain(..) {
            sockets.remove(h);
        }
        if stopping {
            c.served_open.store(0, Ordering::Relaxed);
            c.read_open.store(0, Ordering::Relaxed);
            return Ok(());
        }
        let mut busy = false;

        if let Some(forward) = serve {
            let mut i = 0;
            while i < listeners.len() {
                let h = listeners[i];
                let s = sockets.get_mut::<tcp::Socket>(h);
                if s.is_active() {
                    listeners.swap_remove(i);
                    let remote = s.remote_endpoint();
                    let addr = remote.map(|e| e.addr);
                    if let Some(why) = admit(&limits, &peer_tx, &splices, addr) {
                        println!("mesh refused {remote:?}: {why}");
                        c.served_refused.fetch_add(1, Ordering::Relaxed);
                        s.abort();
                        dying.push(h);
                        busy = true;
                        continue;
                    }
                    let local = TcpStream::connect_timeout(&forward, Duration::from_secs(3))
                        .and_then(|stream| local_ready(&stream).map(|()| stream));
                    match local {
                        Ok(stream) => {
                            println!("mesh accept {remote:?} -> {forward}");
                            c.served_total.fetch_add(1, Ordering::Relaxed);
                            let mut sp = Splice::new(h, stream, Kind::Served);
                            sp.remote = addr;
                            splices.push(sp);
                        }
                        Err(e) => {
                            eprintln!("forward {forward} failed: {e}");
                            s.abort();
                            dying.push(h);
                        }
                    }
                    busy = true;
                } else {
                    i += 1;
                }
            }
        }

        // Dial `peer` for a local stream; `head` goes to the mesh first.
        let mut dial = |stream: TcpStream, peer: Ipv6Addr, far: u16, head: Vec<u8>, sockets: &mut SocketSet<'static>| {
            let mut s = new_socket();
            s.set_timeout(Some(CONNECT_TIMEOUT.into()));
            next_port = if next_port == u16::MAX { 49152 } else { next_port + 1 };
            let to = (IpAddress::Ipv6(peer), far);
            if let Err(e) = s.connect(iface.context(), to, next_port) {
                eprintln!("mesh connect [{peer}]:{far}: {e}");
                return;
            }
            c.read_total.fetch_add(1, Ordering::Relaxed);
            let mut sp = Splice::new(sockets.add(s), stream, Kind::Read);
            sp.head = head;
            splices.push(sp);
        };

        for conn in &connects {
            // A bounded take per poll: a connect loop must not keep this
            // drain going forever, or the gates are never read and every
            // splice starves. Once read, a whole take's worth is evictable.
            for _ in 0..GATES_PER_LISTENER {
                let Ok((stream, from)) = conn.listener.accept() else { break };
                // A failure here costs this one connection (the local client
                // sees it closed), never the stack.
                if let Err(e) = local_ready(&stream) {
                    eprintln!("local accept {from}: {e}");
                    continue;
                }
                busy = true;
                let (peer, far) = (conn.peer, conn.port);
                let Some(token) = conn.token else {
                    println!("local accept {from} -> mesh [{peer}]:{far}");
                    dial(stream, peer, far, Vec::new(), &mut sockets);
                    continue;
                };
                let Ok(port) = conn.listener.local_addr().map(|a| a.port()) else { continue };
                // `gates` is oldest first. Over a budget, the oldest silent gate
                // in that budget makes room, or the newcomer is turned away.
                let silent = |g: &Gate| g.pumped && g.buf.is_empty();
                let victim = if gates.iter().filter(|g| g.port == port).count() >= GATES_PER_LISTENER {
                    Some(gates.iter().position(|g| g.port == port && silent(g)))
                } else if gates.len() >= GATES_MAX {
                    Some(gates.iter().position(silent))
                } else {
                    None
                };
                match victim {
                    Some(Some(i)) => {
                        gates.remove(i);
                        eprintln!("local read refused: still silent");
                    }
                    Some(None) => {
                        eprintln!("local read refused: too many waiting");
                        continue;
                    }
                    None => {}
                }
                let until = std::time::Instant::now() + HEAD_TIMEOUT;
                gates.push(Gate { stream, peer, far, token, port, buf: Vec::new(), scanned: 0, pumped: false, until });
            }
        }

        // Nothing reaches the mesh until the request carries the token.
        let mut i = 0;
        while i < gates.len() {
            let g = &mut gates[i];
            let mut verdict = None;
            g.pumped = true;
            match g.stream.read(&mut buf[..HEAD_MAX + 1]) {
                Ok(0) => verdict = Some(Err("closed before the head")),
                Ok(n) => {
                    busy = true;
                    g.buf.extend_from_slice(&buf[..n]);
                    verdict = check_head(&g.buf, g.scanned, &g.token);
                    // The end marker may straddle this read and the next.
                    g.scanned = g.buf.len().saturating_sub(3);
                }
                Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::Interrupted) => {}
                Err(_) => verdict = Some(Err("read failed")),
            }
            if verdict.is_none() && std::time::Instant::now() > g.until {
                verdict = Some(Err("head timed out"));
            }
            match verdict {
                None => i += 1,
                Some(v) => {
                    let g = gates.remove(i);
                    match v {
                        Ok(head) => {
                            println!("local read -> mesh [{}]:{}", g.peer, g.far);
                            dial(g.stream, g.peer, g.far, head, &mut sockets);
                        }
                        // Never log the head: it holds the token.
                        Err(why) => eprintln!("local read refused: {why}"),
                    }
                }
            }
        }

        splices.retain_mut(|sp| {
            let s = sockets.get_mut::<tcp::Socket>(sp.handle);
            if sp.kind == Kind::Read && s.may_send() && s.timeout() != Some(IDLE_TIMEOUT.into()) {
                // Connected: from here the idle timeout decides when a friend is gone.
                s.set_timeout(Some(IDLE_TIMEOUT.into()));
            }
            if sp.kind == Kind::Read
                && !sp.stall_noted
                && s.state() == tcp::State::SynSent
                && sp.opened.elapsed() >= STALL_AFTER
            {
                sp.stall_noted = true;
                if let Some(IpAddress::Ipv6(peer)) = s.remote_endpoint().map(|e| e.addr) {
                    let now = std::time::Instant::now();
                    if stall_noted_at.get(&peer).is_none_or(|t| now.duration_since(*t) >= STALL_EVERY) {
                        stall_noted_at.insert(peer, now);
                        println!("mesh read [{peer}]: no answer to the SYN, asking for a fresh session");
                        ctl.stalled.lock().unwrap().push(peer);
                    }
                }
            }
            let (rx, tx) = match sp.kind {
                Kind::Served => (&c.served_rx, &c.served_tx),
                Kind::Read => (&c.read_rx, &c.read_tx),
            };
            let mut sent: u64 = 0;

            // mesh -> local
            if sp.pending.is_empty()
                && s.can_recv()
                && let Ok(n) = s.recv_slice(&mut buf)
            {
                sp.pending.extend_from_slice(&buf[..n]);
                rx.fetch_add(n as u64, Ordering::Relaxed);
                busy |= n > 0;
            }
            if !sp.pending.is_empty() {
                match sp.stream.write(&sp.pending) {
                    Ok(n) => {
                        sp.pending.drain(..n);
                        busy = true;
                    }
                    Err(e) if e.kind() == ErrorKind::WouldBlock => {}
                    Err(e) => {
                        eprintln!("local write failed: {e}");
                        sp.pending.clear();
                        s.abort();
                    }
                }
            }

            // local -> mesh: the checked head first, then the stream.
            if !sp.head.is_empty()
                && s.may_send()
                && let Ok(n) = s.send_slice(&sp.head)
            {
                sp.head.drain(..n);
                tx.fetch_add(n as u64, Ordering::Relaxed);
                sent += n as u64;
                busy |= n > 0;
            }
            if sp.head.is_empty() && !sp.local_eof && s.may_send() && s.send_capacity() > s.send_queue() {
                let room = (s.send_capacity() - s.send_queue()).min(buf.len());
                match sp.stream.read(&mut buf[..room]) {
                    Ok(0) => {
                        sp.local_eof = true;
                        s.close();
                    }
                    Ok(n) => {
                        let _ = s.send_slice(&buf[..n]);
                        tx.fetch_add(n as u64, Ordering::Relaxed);
                        sent += n as u64;
                        busy = true;
                    }
                    Err(e) if e.kind() == ErrorKind::WouldBlock => {}
                    Err(e) => {
                        eprintln!("local read failed: {e}");
                        sp.local_eof = true;
                        s.abort();
                    }
                }
            }

            if sp.kind == Kind::Served && sent > 0 {
                session_tx += sent;
                if let Some(a) = sp.remote {
                    let total = peer_tx.entry(a).or_default();
                    *total += sent;
                    if limits.per_peer_bytes > 0 && *total >= limits.per_peer_bytes {
                        sp.over = true;
                    }
                }
            }

            // Mesh side finished sending and everything is flushed locally.
            let mesh_fin = matches!(
                s.state(),
                tcp::State::CloseWait | tcp::State::LastAck | tcp::State::Closing | tcp::State::TimeWait
            );
            if mesh_fin && !s.can_recv() && sp.pending.is_empty() && !sp.local_shut {
                sp.local_shut = true;
                let _ = sp.stream.shutdown(std::net::Shutdown::Write);
            }

            // smoltcp keeps received bytes readable after Closed/TimeWait, so a
            // splice lives until they have reached the local stream too.
            let ended = matches!(s.state(), tcp::State::Closed | tcp::State::TimeWait);
            let done = ended && !s.can_recv() && sp.pending.is_empty();
            if done {
                if !sp.local_shut {
                    // Closed without the peer's FIN (RST or timeout): reset the
                    // local client so a cut-off body is an error, not a clean EOF.
                    let _ = socket2::SockRef::from(&sp.stream).set_linger(Some(Duration::ZERO));
                }
                sockets.remove(sp.handle);
            }
            !done
        });

        // Over the total: sharing goes off (the next poll cuts everything served).
        if limits.total_bytes > 0 && session_tx >= limits.total_bytes && capped_gen != Some(generation) {
            println!("mesh sharing off: {session_tx} bytes sent, cap {}", limits.total_bytes);
            capped_gen = Some(generation);
            ctl.cap_reached.store(true, Ordering::SeqCst);
        }
        // Over a visitor's cap: cut those splices now, with an RST.
        splices.retain(|sp| {
            if !sp.over {
                return true;
            }
            c.served_refused.fetch_add(1, Ordering::Relaxed);
            sockets.get_mut::<tcp::Socket>(sp.handle).abort();
            let _ = socket2::SockRef::from(&sp.stream).set_linger(Some(Duration::ZERO));
            dying.push(sp.handle);
            false
        });

        let served = splices.iter().filter(|sp| sp.kind == Kind::Served).count();
        c.served_open.store(served as u64, Ordering::Relaxed);
        c.read_open.store((splices.len() - served) as u64, Ordering::Relaxed);
        ctl.sockets.store(sockets.iter().count() as u64, Ordering::Relaxed);

        if !busy {
            let wait = iface
                .poll_delay(Instant::now(), &sockets)
                .map(|d| Duration::from_micros(d.total_micros()))
                .unwrap_or(Duration::from_millis(5))
                .min(Duration::from_millis(2));
            std::thread::sleep(wait);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const T: Token = [0xab; 16];

    fn check(head: &str) -> Option<std::result::Result<String, &'static str>> {
        check_head(head.as_bytes(), 0, &T).map(|r| r.map(|b| String::from_utf8(b).unwrap()))
    }

    #[test]
    fn a_visitor_without_an_address_is_turned_away() {
        let none: HashMap<IpAddress, u64> = HashMap::new();
        let open = ServeLimits::default();
        assert_eq!(admit(&open, &none, &[], None), Some("no remote address"));
        let a = IpAddress::Ipv6(Ipv6Addr::LOCALHOST);
        assert_eq!(admit(&open, &none, &[], Some(a)), None, "no caps set: let it in");
        let capped = ServeLimits { per_peer_bytes: 10, ..Default::default() };
        let spent: HashMap<IpAddress, u64> = [(a, 10)].into();
        assert_eq!(admit(&capped, &spent, &[], Some(a)), Some("over its byte cap"));
    }

    #[test]
    fn the_token_is_checked_and_taken_out_of_the_path() {
        let tok = token_hex(&T);
        assert_eq!(check(&format!("GET /{tok}/abc HTTP/1.1\r\nHost: x")), None, "head not complete yet");
        assert_eq!(
            check(&format!("GET /{tok}/abc HTTP/1.1\r\nHost: x\r\nconnection: keep-alive\r\nKeep-Alive: 5\r\n\r\nbody")),
            Some(Ok("GET /abc HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\nbody".into())),
            "plain request: one per connection, body kept"
        );
        assert_eq!(check(&format!("GET /{tok} HTTP/1.1\r\n\r\n")), Some(Ok("GET / HTTP/1.1\r\nConnection: close\r\n\r\n".into())));
        assert_eq!(check(&format!("GET /{tok}?x=1 HTTP/1.1\r\n\r\n")), Some(Ok("GET /?x=1 HTTP/1.1\r\nConnection: close\r\n\r\n".into())));
        let ws = "Upgrade: websocket\r\nConnection: keep-alive, Upgrade\r\n\r\n";
        assert_eq!(check(&format!("GET /{tok} HTTP/1.1\r\n{ws}")), Some(Ok(format!("GET / HTTP/1.1\r\n{ws}"))), "websocket untouched");
        // Any other Upgrade, or one the Connection header does not name, is a
        // plain request: still one per connection.
        for other in ["Upgrade: test\r\nConnection: Upgrade", "Upgrade: websocket"] {
            assert_eq!(
                check(&format!("GET /{tok} HTTP/1.1\r\n{other}\r\n\r\n")),
                Some(Ok("GET / HTTP/1.1\r\nUpgrade: ".to_string() + other.lines().next().unwrap().trim_start_matches("Upgrade: ") + "\r\nConnection: close\r\n\r\n")),
                "{other:?}"
            );
        }
        // Resuming the search mid-buffer still finds an end that straddles reads.
        let whole = format!("GET /{tok} HTTP/1.1\r\n\r\n");
        // Last read ended one byte short ("..\r\n\r"), so the scan resumes at that length - 3.
        let resume = (whole.len() - 1) - 3;
        assert_eq!(check_head(&whole.as_bytes()[..whole.len() - 1], 0, &T), None);
        assert!(matches!(check_head(whole.as_bytes(), resume, &T), Some(Ok(_))));

        for bad in [
            "GET / HTTP/1.1\r\n\r\n".to_string(),
            "GET /abc HTTP/1.1\r\n\r\n".to_string(),
            format!("GET /{} HTTP/1.1\r\n\r\n", token_hex(&[0xac; 16])),
            format!("GET /{}x HTTP/1.1\r\n\r\n", tok),
            format!("GET /{} HTTP/1.1\r\n\r\n", tok.to_uppercase()),
            format!("GET /{} HTTP/1.1\r\n\r\n", &tok[..31]),
            format!("/{tok}\r\n\r\n"),
        ] {
            assert!(matches!(check(&bad), Some(Err(_))), "refused: {bad:?}");
        }
        let long = format!("GET /{tok} HTTP/1.1\r\nX: {}", "a".repeat(HEAD_MAX));
        assert_eq!(check(&long), Some(Err("head too long")), "no end in sight");
    }

    /// A queue standing in for the mesh, for driving smoltcp by hand.
    struct QueueDevice {
        rx: VecDeque<Vec<u8>>,
        tx: Vec<Vec<u8>>,
    }
    struct QRx(Vec<u8>);
    struct QTx<'a>(&'a mut Vec<Vec<u8>>);
    impl RxToken for QRx {
        fn consume<R, F: FnOnce(&[u8]) -> R>(self, f: F) -> R {
            f(&self.0)
        }
    }
    impl TxToken for QTx<'_> {
        fn consume<R, F: FnOnce(&mut [u8]) -> R>(self, len: usize, f: F) -> R {
            let mut buf = vec![0u8; len];
            let r = f(&mut buf);
            self.0.push(buf);
            r
        }
    }
    impl Device for QueueDevice {
        type RxToken<'a> = QRx;
        type TxToken<'a> = QTx<'a>;
        fn receive(&mut self, _: Instant) -> Option<(QRx, QTx<'_>)> {
            let pkt = self.rx.pop_front()?;
            Some((QRx(pkt), QTx(&mut self.tx)))
        }
        fn transmit(&mut self, _: Instant) -> Option<QTx<'_>> {
            Some(QTx(&mut self.tx))
        }
        fn capabilities(&self) -> DeviceCapabilities {
            let mut caps = DeviceCapabilities::default();
            caps.medium = Medium::Ip;
            caps.max_transmission_unit = 1280;
            caps
        }
    }

    fn segment(src: Ipv6Addr, dst: Ipv6Addr, repr: &smoltcp::wire::TcpRepr) -> Vec<u8> {
        use smoltcp::phy::ChecksumCapabilities;
        use smoltcp::wire::{IpProtocol, Ipv6Packet, Ipv6Repr, TcpPacket};
        let ip = Ipv6Repr {
            src_addr: src,
            dst_addr: dst,
            next_header: IpProtocol::Tcp,
            payload_len: repr.buffer_len(),
            hop_limit: 64,
        };
        let mut buf = vec![0u8; ip.buffer_len() + repr.buffer_len()];
        let mut pkt = Ipv6Packet::new_unchecked(&mut buf);
        ip.emit(&mut pkt);
        let mut tcp = TcpPacket::new_unchecked(pkt.payload_mut());
        repr.emit(&mut tcp, &IpAddress::Ipv6(src), &IpAddress::Ipv6(dst), &ChecksumCapabilities::default());
        buf
    }

    /// The last segment the stack sent, as (seq, ack, window).
    fn last_sent(dev: &QueueDevice) -> (u32, u32, u16) {
        let p = dev.tx.last().expect("the stack answered");
        let t = &p[40..];
        let be = |i: usize| u32::from_be_bytes([t[i], t[i + 1], t[i + 2], t[i + 3]]);
        (be(4), be(8), u16::from_be_bytes([t[14], t[15]]))
    }

    /// LogePad 2026-11-05 22:17:37: the mesh thread died on smoltcp 0.12's
    /// "attempt to subtract sequence numbers with underflow". 0.12 took in any
    /// bytes that fit the receive buffer, even past the window it last
    /// advertised (smoltcp f56ed8b fixed that in 0.13). Here the window went
    /// to zero, the app read the data, and the peer's zero-window probe landed
    /// before the window update went out: one byte past the advertised edge,
    /// and the next poll worked out the window as `last_ack + last_win -
    /// next_ack`, below zero.
    #[test]
    fn a_probe_past_a_zero_window_does_not_kill_the_stack() {
        use smoltcp::wire::{TcpControl, TcpRepr, TcpSeqNumber};
        let me: Ipv6Addr = "fd00::1".parse().unwrap();
        let peer: Ipv6Addr = "fd00::2".parse().unwrap();
        let mut dev = QueueDevice { rx: VecDeque::new(), tx: Vec::new() };
        let mut iface = Interface::new(Config::new(HardwareAddress::Ip), &mut dev, Instant::from_millis(0));
        iface.update_ip_addrs(|a| {
            let _ = a.push(IpCidr::new(IpAddress::Ipv6(me), 8));
        });
        let mut sockets = SocketSet::new(vec![]);
        let mut s = tcp::Socket::new(tcp::SocketBuffer::new(vec![0; 6]), tcp::SocketBuffer::new(vec![0; 64]));
        // The default 10 ms ACK delay, as on the mesh (new_socket).
        s.listen(80).unwrap();
        let h = sockets.add(s);
        let now = std::cell::Cell::new(0i64);
        let feed = |iface: &mut Interface, dev: &mut QueueDevice, sockets: &mut SocketSet, pkt: Vec<u8>| {
            dev.rx.push_back(pkt);
            now.set(now.get() + 10);
            iface.poll(Instant::from_millis(now.get()), dev, sockets);
        };
        let templ = TcpRepr {
            src_port: 40000,
            dst_port: 80,
            control: TcpControl::None,
            seq_number: TcpSeqNumber(1000),
            ack_number: None,
            window_len: 4096,
            window_scale: None,
            max_seg_size: None,
            sack_permitted: false,
            sack_ranges: [None, None, None],
            timestamp: None,
            payload: &[],
        };
        feed(&mut iface, &mut dev, &mut sockets, segment(peer, me, &TcpRepr { control: TcpControl::Syn, ..templ }));
        let (local_seq, _, _) = last_sent(&dev);
        let ack = Some(TcpSeqNumber(local_seq as i32) + 1);
        feed(&mut iface, &mut dev, &mut sockets, segment(peer, me, &TcpRepr { seq_number: TcpSeqNumber(1001), ack_number: ack, ..templ }));
        feed(
            &mut iface,
            &mut dev,
            &mut sockets,
            segment(peer, me, &TcpRepr { seq_number: TcpSeqNumber(1001), ack_number: ack, payload: b"abcdef", ..templ }),
        );
        now.set(now.get() + 20);
        iface.poll(Instant::from_millis(now.get()), &mut dev, &mut sockets);
        assert_eq!(last_sent(&dev).2, 0, "the window is full");
        let mut got = [0u8; 6];
        assert_eq!(sockets.get_mut::<tcp::Socket>(h).recv_slice(&mut got).unwrap(), 6);
        assert_eq!(&got, b"abcdef");
        // The probe arrives before the stack has polled to say the window is open.
        feed(
            &mut iface,
            &mut dev,
            &mut sockets,
            segment(peer, me, &TcpRepr { seq_number: TcpSeqNumber(1007), ack_number: ack, payload: b"g", ..templ }),
        );
        let sock = sockets.get_mut::<tcp::Socket>(h);
        assert_eq!(sock.state(), tcp::State::Established, "the connection lives on");
        now.set(now.get() + 10);
        iface.poll(Instant::from_millis(now.get()), &mut dev, &mut sockets);
    }

    /// A signer's door is not on MESH_PORT: `connect_port_to` dials the far
    /// port it was given, keeps its own listener and token apart from the
    /// vault's for the same peer, and `close_connect` closes both.
    #[test]
    fn connect_port_to_dials_the_far_port_it_was_given() {
        let (to_mesh, mut out) = tokio::sync::mpsc::channel::<Vec<u8>>(1024);
        let (_to_stack, from_mesh) = std::sync::mpsc::channel::<Vec<u8>>();
        let ctl = Control::new();
        let c = ctl.clone();
        let me: Ipv6Addr = "fd00::1".parse().unwrap();
        let peer: Ipv6Addr = "fd00::2".parse().unwrap();
        let thread = std::thread::spawn(move || run_with(me, 1280, to_mesh, from_mesh, &c));
        let signer = ctl.connect_port_to(peer, 4846).unwrap();
        let vault = ctl.connect_port(peer).unwrap();
        assert_ne!(signer.port, vault.port, "one listener per far port");
        assert_ne!(signer.token, vault.token);
        assert_eq!(ctl.connect_port_to(peer, 4846).unwrap(), signer, "reused while open");
        assert!(ctl.connect_port_to(peer, 0).is_err());
        let syn_to = |out: &mut tokio::sync::mpsc::Receiver<Vec<u8>>| {
            let end = std::time::Instant::now() + Duration::from_secs(5);
            while std::time::Instant::now() < end {
                if let Ok(p) = out.try_recv() {
                    if p.len() >= 54 && p[6] == 6 && p[40 + 13] & 0x02 != 0 {
                        return Some(u16::from_be_bytes([p[42], p[43]]));
                    }
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            None
        };
        let mut s = TcpStream::connect(("127.0.0.1", signer.port)).unwrap();
        s.write_all(format!("GET /{} HTTP/1.1\r\n\r\n", token_hex(&signer.token.unwrap())).as_bytes()).unwrap();
        assert_eq!(syn_to(&mut out), Some(4846), "the signer read goes to its door's port");
        let mut v = TcpStream::connect(("127.0.0.1", vault.port)).unwrap();
        v.write_all(format!("GET /{} HTTP/1.1\r\n\r\n", token_hex(&vault.token.unwrap())).as_bytes()).unwrap();
        assert_eq!(syn_to(&mut out), Some(MESH_PORT), "the vault read still goes to MESH_PORT");
        ctl.close_connect(peer);
        assert!(ctl.connect_ports().is_empty(), "both listeners closed");
        ctl.stop();
        assert!(thread.join().unwrap().is_ok());
    }

    /// A read whose SYN goes unanswered reports its peer once, and again
    /// only after STALL_EVERY, so the embedder can end a session the peer
    /// (restarted) no longer holds.
    #[test]
    fn a_read_with_no_answer_reports_its_peer() {
        let (to_mesh, mut out) = tokio::sync::mpsc::channel::<Vec<u8>>(1024);
        let (_to_stack, from_mesh) = std::sync::mpsc::channel::<Vec<u8>>();
        let ctl = Control::new();
        let c = ctl.clone();
        let me: Ipv6Addr = "fd00::1".parse().unwrap();
        let peer: Ipv6Addr = "fd00::2".parse().unwrap();
        let thread = std::thread::spawn(move || run_with(me, 1280, to_mesh, from_mesh, &c));
        let signer = ctl.connect_port_to(peer, 4846).unwrap();
        let open = || {
            let mut s = TcpStream::connect(("127.0.0.1", signer.port)).unwrap();
            s.write_all(format!("GET /{} HTTP/1.1\r\n\r\n", token_hex(&signer.token.unwrap())).as_bytes()).unwrap();
            s
        };
        let _a = open();
        std::thread::sleep(STALL_AFTER / 2);
        assert!(ctl.take_stalled().is_empty(), "not yet");
        std::thread::sleep(STALL_AFTER);
        assert_eq!(ctl.take_stalled(), vec![peer], "the SYN went unanswered");
        let _b = open();
        std::thread::sleep(STALL_AFTER * 2);
        assert!(ctl.take_stalled().is_empty(), "a second read inside STALL_EVERY adds nothing");
        std::thread::sleep(STALL_EVERY);
        let _c = open();
        std::thread::sleep(STALL_AFTER * 2);
        assert_eq!(ctl.take_stalled(), vec![peer], "reported again after STALL_EVERY");
        while out.try_recv().is_ok() {}
        ctl.stop();
        assert!(thread.join().unwrap().is_ok());
    }

    #[test]
    fn only_a_syns_own_copies_are_dropped() {
        let pkt = |sport: u16, seq: u32, fl: u8| {
            let mut p = vec![0u8; 60];
            p[0] = 0x60;
            p[6] = 6;
            p[8] = 0xfd;
            p[24] = 0xfd;
            p[40..42].copy_from_slice(&sport.to_be_bytes());
            p[42..44].copy_from_slice(&MESH_PORT.to_be_bytes());
            p[44..48].copy_from_slice(&seq.to_be_bytes());
            p[53] = fl;
            p
        };
        let mut seen = SynSeen::default();
        let t0 = std::time::Instant::now();
        assert!(!seen.is_copy(&pkt(5555, 7, 0x02), t0), "first SYN goes in");
        assert!(seen.is_copy(&pkt(5555, 7, 0x02), t0), "its copy is dropped");
        assert!(!seen.is_copy(&pkt(5555, 8, 0x02), t0), "new sequence: a new connection");
        assert!(!seen.is_copy(&pkt(5556, 7, 0x02), t0), "other source port");
        assert!(!seen.is_copy(&pkt(5555, 7, 0x12), t0), "a SYN-ACK is not a first contact");
        assert!(!seen.is_copy(&pkt(5555, 7, 0x10), t0), "nor an ACK");
        let later = t0 + SYN_COPY_WINDOW + Duration::from_secs(1);
        assert!(!seen.is_copy(&pkt(5555, 7, 0x02), later), "past the window it is new again");
        for i in 0..SYN_SEEN_MAX as u32 + 10 {
            seen.is_copy(&pkt(6000, i, 0x02), later);
        }
        assert_eq!(seen.0.len(), SYN_SEEN_MAX, "bounded");
    }

    /// The stack dies; it starts over by itself, and the loopback port handed
    /// out before still reaches the mesh with the same token.
    #[test]
    fn a_stack_that_panics_starts_over_on_the_same_ports() {
        let (to_mesh, mut out) = tokio::sync::mpsc::channel::<Vec<u8>>(1024);
        let (_to_stack, from_mesh) = std::sync::mpsc::channel::<Vec<u8>>();
        let ctl = Control::new();
        let c = ctl.clone();
        let me: Ipv6Addr = "fd00::1".parse().unwrap();
        let peer: Ipv6Addr = "fd00::2".parse().unwrap();
        let thread = std::thread::spawn(move || run_with(me, 1280, to_mesh, from_mesh, &c));
        let before = ctl.connect_port(peer).unwrap();
        let syn_out = |out: &mut tokio::sync::mpsc::Receiver<Vec<u8>>| {
            let end = std::time::Instant::now() + Duration::from_secs(5);
            while std::time::Instant::now() < end {
                if let Ok(p) = out.try_recv() {
                    if p.len() >= 54 && p[6] == 6 && p[40 + 13] & 0x02 != 0 {
                        return true;
                    }
                }
                std::thread::sleep(Duration::from_millis(5));
            }
            false
        };
        let dial = |port: u16| {
            let mut s = TcpStream::connect(("127.0.0.1", port)).unwrap();
            s.write_all(format!("GET /{} HTTP/1.1\r\n\r\n", token_hex(&before.token.unwrap())).as_bytes()).unwrap();
            s
        };
        let _a = dial(before.port);
        assert!(syn_out(&mut out), "the stack dials the mesh before the panic");

        ctl.panic_next.store(true, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(300));
        assert!(!thread.is_finished(), "the stack thread lives on");
        let after = ctl.connect_port(peer).unwrap();
        assert_eq!((after.port, after.token), (before.port, before.token), "the same base URL");
        while out.try_recv().is_ok() {}
        let _b = dial(after.port);
        assert!(syn_out(&mut out), "the stack dials the mesh after the restart");

        ctl.stop();
        assert!(thread.join().unwrap().is_ok());
    }
}
