//! The call door: a voice or video call's media over a direct FIPS link to
//! the one device the call was accepted with (calls plan §1, E3-E5).
//!
//! The app's WebRTC sends its packets to a loopback UDP port (`call_open`).
//! Each datagram goes out as one IPv6/UDP packet from this node's mesh
//! address to the peer's, port [`CALL_PORT`]; the peer's packets to that
//! port come back to the app's socket. Nothing else reaches it:
//! - one call at a time, set up by `call_allow` after the user accepted,
//!   which gives the engine a call grant for that one device key (fips fork
//!   `call_allow`: reflexive address only, never LAN);
//! - media moves only while the peer is a **direct** link. Routed through a
//!   seed it stops: punching that has not gone direct within
//!   [`PUNCH_DEADLINE`] fails with "no direct path", a direct link that
//!   drops fails with "connection lost". A failed call revokes its grant at
//!   once. There is no fallback through the seeds (Logen, 2026-12-01);
//! - [`RATE`] bytes/s each way, and datagrams over the mesh MTU are dropped;
//! - only a loopback sender, the first one, feeds the door.
//!
//! Own-devices mode only: the own-devices filter hands the door its packets
//! (`take`), ahead of the strangers' stack.

use std::net::{Ipv6Addr, SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use fips::identity::PeerIdentity;
use fips::upper::tun::TunOutboundTx;
use serde::Serialize;

/// The mesh UDP port call media uses on both ends.
pub const CALL_PORT: u16 = 5004;
/// Another call is open.
pub const ERR_BUSY: i32 = -11;
/// `call_open` for a call id that is not the open call.
pub const ERR_NO_CALL: i32 = -12;

/// How long the punch may take to give a direct link.
pub const PUNCH_DEADLINE: Duration = Duration::from_secs(15);
/// The grant's life; refreshed every [`GRANT_REFRESH`] while the call is up,
/// so a call whose app died loses its grant within this.
const GRANT_TTL_S: u64 = 90;
const GRANT_REFRESH: Duration = Duration::from_secs(30);
/// Bytes/s each way: 6 Mbit/s, room for 720p video.
pub const RATE: u64 = 750_000;
const UDP: u8 = 17;
const POLL: Duration = Duration::from_millis(200);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum CallState {
    Punching,
    Direct,
    Failed,
}

/// The state after one look at the link: `direct` is whether the peer is a
/// direct link now, `elapsed` the time since `call_allow`.
pub fn next_state(
    now: (CallState, Option<&'static str>),
    direct: bool,
    elapsed: Duration,
) -> (CallState, Option<&'static str>) {
    match now.0 {
        CallState::Punching if direct => (CallState::Direct, None),
        CallState::Punching if elapsed >= PUNCH_DEADLINE => (CallState::Failed, Some("no direct path")),
        CallState::Direct if !direct => (CallState::Failed, Some("connection lost")),
        _ => now,
    }
}

/// Where the door sends: set by `attach` when an own-devices node starts.
struct Mesh {
    me: Ipv6Addr,
    max_payload: usize,
    to_mesh: TunOutboundTx,
}

struct Live {
    call_id: String,
    npub: String,
    peer: Ipv6Addr,
    me: Ipv6Addr,
    max_payload: usize,
    to_mesh: TunOutboundTx,
    sock: UdpSocket,
    port: u16,
    app: Mutex<Option<SocketAddr>>,
    state: Mutex<(CallState, Option<&'static str>)>,
    started: Instant,
    stop: AtomicBool,
    rx: AtomicU64,
    tx: AtomicU64,
    dropped: AtomicU64,
    rate_in: Bucket,
    rate_out: Bucket,
}

impl Live {
    fn state(&self) -> (CallState, Option<&'static str>) {
        *self.state.lock().unwrap_or_else(|e| e.into_inner())
    }
}

struct Open {
    live: Arc<Live>,
    thread: Option<std::thread::JoinHandle<()>>,
}

static MESH: Mutex<Option<Mesh>> = Mutex::new(None);
static CALL: Mutex<Option<Open>> = Mutex::new(None);

fn lock<T>(m: &'static Mutex<T>) -> std::sync::MutexGuard<'static, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Called by `start` in own-devices mode.
pub fn attach(me: Ipv6Addr, mtu: usize, to_mesh: TunOutboundTx) {
    *lock(&MESH) = Some(Mesh { me, max_payload: mtu.saturating_sub(48), to_mesh });
}

/// Called by `stop`: ends any call (the node's grant goes with the node).
pub fn detach() {
    *lock(&MESH) = None;
    if let Some(open) = lock(&CALL).take() {
        close(open);
    }
}

fn close(mut open: Open) {
    open.live.stop.store(true, Ordering::Relaxed);
    if let Some(t) = open.thread.take() {
        let _ = t.join();
    }
}

/// Allow the punch to `npub` for `call_id` (after Accept on either side),
/// and open the door for it. `dial`: this side starts the punch (the
/// caller). The same call again refreshes the grant.
pub fn call_allow(npub: &str, call_id: &str, dial: bool) -> Result<(), i32> {
    let Ok(peer) = PeerIdentity::from_npub(npub) else { return Err(crate::ERR_BAD_NPUB) };
    if call_id.is_empty() || call_id.len() > 128 {
        return Err(crate::ERR_CONFIG);
    }
    let (control, own_device) = match crate::state().as_ref() {
        Some(run) => (run.control.clone(), run.own.as_ref().is_some_and(|o| o.contains(npub))),
        None => return Err(crate::ERR_NOT_RUNNING),
    };
    // A call is with someone else's device; ours never needed a grant.
    if own_device {
        return Err(crate::ERR_CONFIG);
    }
    let (me, max_payload, to_mesh) = match lock(&MESH).as_ref() {
        Some(m) => (m.me, m.max_payload, m.to_mesh.clone()),
        None => return Err(crate::ERR_UNSUPPORTED),
    };
    {
        let mut call = lock(&CALL);
        match call.as_ref() {
            Some(open) if open.live.call_id == call_id => {}
            Some(open) if open.live.state().0 != CallState::Failed => return Err(ERR_BUSY),
            Some(_) => {
                if let Some(old) = call.take() {
                    let old_id = old.live.call_id.clone();
                    close(old);
                    let _ = crate::control_request(&control, "call_revoke", serde_json::json!({ "call_id": old_id }));
                }
            }
            None => {}
        }
    }
    let params = serde_json::json!({ "npub": npub, "call_id": call_id, "ttl_s": GRANT_TTL_S, "dial": dial });
    if let Err(e) = crate::control_request(&control, "call_allow", params) {
        tracing::warn!("call allow {call_id}: {e:#}");
        return Err(crate::ERR_START);
    }
    let mut call = lock(&CALL);
    if call.as_ref().is_some_and(|o| o.live.call_id == call_id) {
        return Ok(());
    }
    if call.is_some() {
        return Err(ERR_BUSY);
    }
    let sock = UdpSocket::bind("127.0.0.1:0").map_err(|_| crate::ERR_START)?;
    sock.set_read_timeout(Some(POLL)).map_err(|_| crate::ERR_START)?;
    let port = sock.local_addr().map_err(|_| crate::ERR_START)?.port();
    let live = Arc::new(Live {
        call_id: call_id.to_string(),
        npub: peer.npub(),
        peer: peer.address().to_ipv6(),
        me,
        max_payload,
        to_mesh,
        sock,
        port,
        app: Mutex::new(None),
        state: Mutex::new((CallState::Punching, None)),
        started: Instant::now(),
        stop: AtomicBool::new(false),
        rx: AtomicU64::new(0),
        tx: AtomicU64::new(0),
        dropped: AtomicU64::new(0),
        rate_in: Bucket::new(RATE),
        rate_out: Bucket::new(RATE),
    });
    let worker = live.clone();
    let thread = std::thread::Builder::new()
        .name("fips-call".into())
        .spawn(move || run(worker, control))
        .map_err(|_| crate::ERR_START)?;
    tracing::info!(call = %call_id, dial, "call door open");
    *call = Some(Open { live, thread: Some(thread) });
    Ok(())
}

/// The loopback port the app's WebRTC sends `call_id`'s media to (its one
/// candidate) and gets the peer's media from.
pub fn call_open(call_id: &str) -> Result<u16, i32> {
    match lock(&CALL).as_ref() {
        Some(open) if open.live.call_id == call_id => Ok(open.live.port),
        _ => Err(ERR_NO_CALL),
    }
}

/// End `call_id`: close the door, revoke the grant (the node drops the
/// link). Always safe to call; 0 even when the call was already gone.
pub fn call_revoke(call_id: &str) -> i32 {
    let open = {
        let mut call = lock(&CALL);
        match call.as_ref() {
            Some(o) if o.live.call_id == call_id => call.take(),
            _ => None,
        }
    };
    if let Some(open) = open {
        close(open);
    }
    let control = crate::state().as_ref().map(|r| r.control.clone());
    let Some(control) = control else { return 0 };
    match crate::control_request(&control, "call_revoke", serde_json::json!({ "call_id": call_id })) {
        Ok(_) => 0,
        Err(e) => {
            tracing::warn!("call revoke {call_id}: {e:#}");
            crate::ERR_START
        }
    }
}

#[derive(Serialize)]
struct Row {
    call_id: String,
    npub: String,
    state: CallState,
    #[serde(skip_serializing_if = "Option::is_none")]
    reason: Option<&'static str>,
    rx_bytes: u64,
    tx_bytes: u64,
    dropped: u64,
}

/// `{"calls":[{call_id, npub, state: punching|direct|failed, reason, ...}]}`.
pub fn calls_json() -> String {
    let rows: Vec<Row> = lock(&CALL)
        .as_ref()
        .map(|o| {
            let l = &o.live;
            let (state, reason) = l.state();
            Row {
                call_id: l.call_id.clone(),
                npub: l.npub.clone(),
                state,
                reason,
                rx_bytes: l.rx.load(Ordering::Relaxed),
                tx_bytes: l.tx.load(Ordering::Relaxed),
                dropped: l.dropped.load(Ordering::Relaxed),
            }
        })
        .into_iter()
        .collect();
    serde_json::json!({ "calls": rows }).to_string()
}

/// From the own-devices filter: true when `pkt` is the open call's media
/// (UDP from the call peer to [`CALL_PORT`]), which the door then owns.
pub fn take(src: Ipv6Addr, pkt: &[u8]) -> bool {
    let live = match lock(&CALL).as_ref() {
        Some(o) if o.live.peer == src => o.live.clone(),
        _ => return false,
    };
    let Some(payload) = udp_payload(pkt, live.me) else { return false };
    let app = *live.app.lock().unwrap_or_else(|e| e.into_inner());
    match app {
        Some(app) if live.state().0 == CallState::Direct && live.rate_in.take(payload.len()) => {
            if live.sock.send_to(payload, app).is_ok() {
                live.rx.fetch_add(payload.len() as u64, Ordering::Relaxed);
                return true;
            }
            live.dropped.fetch_add(1, Ordering::Relaxed);
        }
        _ => {
            live.dropped.fetch_add(1, Ordering::Relaxed);
        }
    }
    true
}

/// The door's thread: app datagrams out to the mesh, and the link watch.
fn run(live: Arc<Live>, control: tokio::sync::mpsc::Sender<fips::control::ControlMessage>) {
    let mut buf = vec![0u8; 2048];
    let mut refreshed = Instant::now();
    while !live.stop.load(Ordering::Relaxed) {
        if let Ok((n, from)) = live.sock.recv_from(&mut buf) {
            send_out(&live, &buf[..n], from);
        }
        let before = live.state();
        let direct = crate::state()
            .as_ref()
            .is_some_and(|r| r.peers.lock().unwrap_or_else(|e| e.into_inner()).contains(&live.npub));
        let after = next_state(before, direct, live.started.elapsed());
        if after != before {
            *live.state.lock().unwrap_or_else(|e| e.into_inner()) = after;
            tracing::info!(call = %live.call_id, state = ?after.0, reason = after.1.unwrap_or(""), "call link");
            if after.0 == CallState::Failed {
                // No seed fallback: the grant goes now, not at its expiry.
                let _ = crate::control_request(&control, "call_revoke", serde_json::json!({ "call_id": live.call_id }));
            }
        }
        if after.0 != CallState::Failed && refreshed.elapsed() >= GRANT_REFRESH {
            refreshed = Instant::now();
            let params = serde_json::json!({ "npub": live.npub, "call_id": live.call_id, "ttl_s": GRANT_TTL_S });
            if let Err(e) = crate::control_request(&control, "call_allow", params) {
                tracing::warn!("call grant refresh {}: {e:#}", live.call_id);
            }
        }
    }
}

fn send_out(live: &Live, data: &[u8], from: SocketAddr) {
    if !from.ip().is_loopback() {
        live.dropped.fetch_add(1, Ordering::Relaxed);
        return;
    }
    {
        let mut app = live.app.lock().unwrap_or_else(|e| e.into_inner());
        match *app {
            None => *app = Some(from),
            Some(a) if a != from => {
                live.dropped.fetch_add(1, Ordering::Relaxed);
                return;
            }
            Some(_) => {}
        }
    }
    let ok = live.state().0 == CallState::Direct
        && data.len() <= live.max_payload
        && live.rate_out.take(data.len())
        && live.to_mesh.try_send(udp_packet(live.me, live.peer, data)).is_ok();
    if ok {
        live.tx.fetch_add(data.len() as u64, Ordering::Relaxed);
    } else {
        live.dropped.fetch_add(1, Ordering::Relaxed);
    }
}

/// One IPv6/UDP packet, [`CALL_PORT`] to [`CALL_PORT`], with its checksum.
pub fn udp_packet(src: Ipv6Addr, dst: Ipv6Addr, data: &[u8]) -> Vec<u8> {
    let udp_len = 8 + data.len();
    let mut p = vec![0u8; 40 + udp_len];
    p[0] = 0x60;
    p[4..6].copy_from_slice(&(udp_len as u16).to_be_bytes());
    p[6] = UDP;
    p[7] = 64;
    p[8..24].copy_from_slice(&src.octets());
    p[24..40].copy_from_slice(&dst.octets());
    p[40..42].copy_from_slice(&CALL_PORT.to_be_bytes());
    p[42..44].copy_from_slice(&CALL_PORT.to_be_bytes());
    p[44..46].copy_from_slice(&(udp_len as u16).to_be_bytes());
    p[48..].copy_from_slice(data);
    let sum = checksum(src, dst, &p[40..]);
    p[46..48].copy_from_slice(&sum.to_be_bytes());
    p
}

/// The UDP payload of a packet to `me`, port [`CALL_PORT`]; `None` for
/// anything else.
pub fn udp_payload(pkt: &[u8], me: Ipv6Addr) -> Option<&[u8]> {
    if pkt.len() < 48 || pkt[0] >> 4 != 6 || pkt[6] != UDP || pkt[24..40] != me.octets() {
        return None;
    }
    let ip_len = u16::from_be_bytes([pkt[4], pkt[5]]) as usize;
    let udp_len = u16::from_be_bytes([pkt[44], pkt[45]]) as usize;
    let dport = u16::from_be_bytes([pkt[42], pkt[43]]);
    if dport != CALL_PORT || udp_len < 8 || udp_len > ip_len || pkt.len() < 40 + udp_len {
        return None;
    }
    Some(&pkt[48..40 + udp_len])
}

fn checksum(src: Ipv6Addr, dst: Ipv6Addr, udp: &[u8]) -> u16 {
    let mut sum: u32 = 0;
    let mut add = |b: &[u8]| {
        for c in b.chunks(2) {
            sum += u32::from(u16::from_be_bytes([c[0], *c.get(1).unwrap_or(&0)]));
        }
    };
    add(&src.octets());
    add(&dst.octets());
    add(&(udp.len() as u32).to_be_bytes());
    add(&[0, 0, 0, UDP]);
    add(udp);
    while sum >> 16 != 0 {
        sum = (sum & 0xffff) + (sum >> 16);
    }
    match !(sum as u16) {
        0 => 0xffff,
        s => s,
    }
}

/// Bytes/s, with up to one second of burst.
struct Bucket {
    rate: u64,
    state: Mutex<(f64, Instant)>,
}

impl Bucket {
    fn new(rate: u64) -> Self {
        Self { rate, state: Mutex::new((rate as f64, Instant::now())) }
    }

    fn take(&self, n: usize) -> bool {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let now = Instant::now();
        let refill = now.duration_since(s.1).as_secs_f64() * self.rate as f64;
        s.0 = (s.0 + refill).min(self.rate as f64);
        s.1 = now;
        if s.0 >= n as f64 {
            s.0 -= n as f64;
            true
        } else {
            false
        }
    }
}

#[cfg(target_os = "android")]
#[path = "call_jni.rs"]
mod jni_api;

#[cfg(test)]
#[path = "call_tests.rs"]
mod tests;
