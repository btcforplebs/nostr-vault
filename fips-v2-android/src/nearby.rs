//! Nearby links: a peer the app found on a radio the engine cannot use
//! itself (AWDL on Apple, reachable only through Network.framework). The app
//! opens a loopback UDP socket per nearby peer, copies datagrams between it
//! and the radio, and hands the engine that loopback address here. Noise
//! still names the peer, so the own-devices and strangers rules are as for
//! any other link.
//!
//! [`connect`] takes only loopback addresses: the AWDL shim never hands the
//! engine a LAN, home or public address. [`connect_local`] is for radios the
//! engine can reach itself once the OS has joined them (Wi-Fi Direct, a phone
//! hotspot, one shared Wi-Fi): it takes only addresses that cannot leave the
//! local link, never a public one. Nothing here adds an address to the Nostr
//! advert.

#[path = "ble_radio.rs"]
pub mod ble_radio;

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use fips::fips_core::identity::PeerIdentity;

use crate::node::NodeControl;
use crate::{ERR_BAD_NPUB, ERR_CONFIG, ERR_NOT_RUNNING, ERR_START, state};

/// How long a port read waits for the node. The transport row is published
/// on the node's tick, so right after start it can be missing for a moment.
const PORT_WAIT: Duration = Duration::from_secs(2);

/// Dial `npub` at `addr`, a `127.0.0.1:<port>` the app relays to the radio.
/// 0, or an error code. A peer already linked gets the address as a path
/// candidate (the engine's `connect`), which is harmless. The engine does not
/// redial on its own (`ConnectPolicy::Manual`): call again when the link
/// drops, or every minute while the peer is still in the browse results.
/// Blocks up to 10 s: call it off the UI thread.
pub fn connect(npub: &str, addr: &str) -> i32 {
    let control = match state().as_ref() {
        Some(run) => run.control.clone(),
        None => return ERR_NOT_RUNNING,
    };
    connect_on(&control, npub, addr)
}

pub(crate) fn connect_on(control: &NodeControl, npub: &str, addr: &str) -> i32 {
    let Ok(peer) = PeerIdentity::from_npub(npub) else { return ERR_BAD_NPUB };
    let Some(addr) = loopback(addr) else { return ERR_CONFIG };
    let params = serde_json::json!({ "npub": peer.npub(), "address": addr.to_string(), "transport": "udp" });
    match control.request("connect", params, Duration::from_secs(10)) {
        Ok(_) => 0,
        Err(e) => {
            tracing::warn!("nearby connect {npub}: {e:#}");
            ERR_START
        }
    }
}

/// Dial `npub` at `addr`, a nearby phone's address on a link the OS joined:
/// Wi-Fi Direct (`192.168.49.x`), a hotspot or one shared Wi-Fi (private
/// IPv4), or IPv4 link-local. 0, or an error code; [`ERR_CONFIG`] for any
/// other address (public, loopback, IPv6: the engine's socket is IPv4 only).
/// Same rules as [`connect`]: not redialled, blocks up to 10 s.
pub fn connect_local(npub: &str, addr: &str) -> i32 {
    let control = match state().as_ref() {
        Some(run) => run.control.clone(),
        None => return ERR_NOT_RUNNING,
    };
    connect_local_on(&control, npub, addr)
}

pub(crate) fn connect_local_on(control: &NodeControl, npub: &str, addr: &str) -> i32 {
    let Ok(peer) = PeerIdentity::from_npub(npub) else { return ERR_BAD_NPUB };
    let Some(addr) = nearby_v4(addr) else { return ERR_CONFIG };
    let params = serde_json::json!({ "npub": peer.npub(), "address": addr.to_string(), "transport": "udp" });
    match control.request("connect", params, Duration::from_secs(10)) {
        Ok(_) => 0,
        Err(e) => {
            tracing::warn!("nearby connect_local {npub}: {e:#}");
            ERR_START
        }
    }
}

/// A private or link-local IPv4 address with a non-zero port: 10/8,
/// 172.16/12, 192.168/16 (Wi-Fi Direct is 192.168.49/24, Android hotspots use
/// 192.168.43/24 or random private ranges, iPhone hotspots 172.20.10/28) and
/// 169.254/16. Nothing routable on the internet, no loopback.
fn nearby_v4(addr: &str) -> Option<SocketAddr> {
    let a: SocketAddr = addr.parse().ok()?;
    let SocketAddr::V4(v4) = a else { return None };
    let ip = v4.ip();
    ((ip.is_private() || ip.is_link_local()) && v4.port() != 0).then_some(a)
}

/// `127.0.0.1:<port>` with a non-zero port, and nothing else.
fn loopback(addr: &str) -> Option<SocketAddr> {
    let a: SocketAddr = addr.parse().ok()?;
    (a.is_ipv4() && a.ip().is_loopback() && a.port() != 0).then_some(a)
}

/// The port the engine's UDP transport is bound to, where the app sends the
/// datagrams it gets from the radio. The asked-for port may have fallen back
/// to one the OS picked (`udp_port::fallback`). Blocks up to 2 s.
pub fn udp_port() -> Result<u16, i32> {
    let control = match state().as_ref() {
        Some(run) => run.control.clone(),
        None => return Err(ERR_NOT_RUNNING),
    };
    udp_port_on(&control).ok_or(ERR_START)
}

pub(crate) fn udp_port_on(control: &NodeControl) -> Option<u16> {
    let end = Instant::now() + PORT_WAIT;
    loop {
        let data = control.request("show_transports", serde_json::json!({}), Duration::from_millis(500));
        if let Some(port) = data.ok().flatten().as_ref().and_then(udp_port_in) {
            return Some(port);
        }
        if Instant::now() >= end {
            return None;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// The first UDP transport's bound port in a `show_transports` answer.
fn udp_port_in(data: &serde_json::Value) -> Option<u16> {
    data["transports"].as_array()?.iter().find_map(|t| {
        if t["type"] != "udp" {
            return None;
        }
        let addr: SocketAddr = t["local_addr"].as_str()?.parse().ok()?;
        (addr.port() != 0).then_some(addr.port())
    })
}

/// `npub` is on a direct link to this node right now (`show_peers`), so a read
/// needs no tree route: the link is the route. Read live, not from the 2 s
/// status copy, so a link that just came up counts.
pub(crate) fn is_direct_peer(control: &NodeControl, npub: &str) -> bool {
    crate::mesh_peers(control).is_ok_and(|peers| peers.iter().any(|p| p == npub))
}

/// JNI for `FipsBridge.nativeConnectLocal` (Android's nearby lanes).
#[cfg(target_os = "android")]
mod jni_api {
    use jni::JNIEnv;
    use jni::objects::{JClass, JString};
    use jni::sys::jint;

    use crate::{ERR_BAD_NPUB, ERR_CONFIG, ERR_START};

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeConnectLocal(
        mut env: JNIEnv,
        _class: JClass,
        npub: JString,
        addr: JString,
    ) -> jint {
        let Ok(npub) = env.get_string(&npub).map(String::from) else { return ERR_BAD_NPUB };
        let Ok(addr) = env.get_string(&addr).map(String::from) else { return ERR_CONFIG };
        std::panic::catch_unwind(move || super::connect_local(&npub, &addr)).unwrap_or(ERR_START)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_nostrvault_fips_FipsBridge_nativeUdpPort(_env: JNIEnv, _class: JClass) -> jint {
        std::panic::catch_unwind(|| super::udp_port().map_or_else(|code| code, i32::from)).unwrap_or(ERR_START)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Identity, decode_nsec, generate_nsec, mesh_peers, node};
    use fips::Config;

    fn offline(bind: &str) -> Config {
        serde_yaml::from_str(&format!(
            "node:\n  control:\n    enabled: false\n  rendezvous:\n    nostr:\n      enabled: false\ndns:\n  enabled: false\ntransports:\n  udp:\n    bind_addr: \"{bind}\"\npeers: []\n"
        ))
        .unwrap()
    }

    fn spawn(bind: &str, name: &str) -> (node::Spawned, String) {
        let nsec = generate_nsec();
        let n = node::spawn(Identity::from_secret_key(decode_nsec(&nsec).unwrap()), offline(bind), name).expect("node");
        let npub = n.npub.clone();
        (n, npub)
    }

    #[test]
    fn only_a_loopback_address_is_taken() {
        assert!(loopback("127.0.0.1:4242").is_some());
        for bad in ["192.168.1.5:4242", "0.0.0.0:4242", "[::1]:4242", "[fe80::1%awdl0]:4242", "127.0.0.1:0", "127.0.0.1", "relay.example:4242", ""] {
            assert!(loopback(bad).is_none(), "{bad} must be refused");
        }
    }

    #[test]
    fn only_a_nearby_v4_address_is_taken() {
        for ok in ["192.168.49.1:4242", "192.168.43.12:9", "10.0.0.7:4242", "172.20.10.1:4242", "172.31.255.1:1", "169.254.3.4:4242"] {
            assert!(nearby_v4(ok).is_some(), "{ok} must be taken");
        }
        for bad in [
            "8.8.8.8:4242", "172.32.0.1:4242", "100.64.0.1:4242", "127.0.0.1:4242", "0.0.0.0:4242",
            "192.168.49.1:0", "192.168.49.1", "[fe80::1%wlan0]:4242", "[fd00::1]:4242", "[2001:db8::1]:4242",
            "relay.example:4242", "",
        ] {
            assert!(nearby_v4(bad).is_none(), "{bad} must be refused");
        }
    }

    /// This machine's own private IPv4, the source a route to a private
    /// address picks (no packet is sent). None on a box with no LAN.
    fn own_private_v4() -> Option<std::net::Ipv4Addr> {
        let s = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
        s.connect("192.168.255.254:9").ok()?;
        match s.local_addr().ok()?.ip() {
            std::net::IpAddr::V4(ip) if ip.is_private() => Some(ip),
            _ => None,
        }
    }

    /// The hotspot / Wi-Fi Direct case: two nodes bound to every interface,
    /// and A is handed B's private LAN address, not loopback. Skipped where
    /// the machine has no private IPv4.
    #[test]
    fn connect_local_links_two_nodes_over_a_lan_address() {
        let Some(ip) = own_private_v4() else {
            eprintln!("no private IPv4 here; skipped");
            return;
        };
        let (b, b_npub) = spawn("0.0.0.0:0", "fips-test-local-b");
        let (a, a_npub) = spawn("0.0.0.0:0", "fips-test-local-a");
        let b_port = udp_port_on(&b.control).expect("b's udp port");
        let t0 = Instant::now();
        assert_eq!(connect_local_on(&a.control, &b_npub, &format!("{ip}:{b_port}")), 0);
        let end = Instant::now() + Duration::from_secs(40);
        while Instant::now() < end && !(is_direct_peer(&a.control, &b_npub) && is_direct_peer(&b.control, &a_npub)) {
            std::thread::sleep(Duration::from_millis(100));
        }
        eprintln!("linked over {ip} in {:?}", t0.elapsed());
        assert!(is_direct_peer(&a.control, &b_npub), "a links b over {ip}");
        assert!(is_direct_peer(&b.control, &a_npub), "b links a");
        for n in [a, b] {
            let _ = n.stop.send(());
            let _ = n.thread.join();
        }
    }

    #[test]
    fn udp_port_reads_the_udp_row() {
        use serde_json::json;
        let data = json!({"transports": [
            {"type": "ethernet", "local_addr": "10.0.0.2:9"},
            {"type": "udp", "local_addr": "0.0.0.0:51234"}
        ]});
        assert_eq!(udp_port_in(&data), Some(51234));
        assert_eq!(udp_port_in(&json!({"transports": [{"type": "udp", "local_addr": "0.0.0.0:0"}]})), None);
        assert_eq!(udp_port_in(&json!({"transports": []})), None);
        assert_eq!(udp_port_in(&json!({})), None);
    }

    /// Two offline nodes (no Nostr, no configured peers): A is handed B's
    /// loopback address the way the AWDL shim will hand it one, and the link
    /// comes up both ways. B's port is read back from the engine, as the shim
    /// does when the OS picked it. Before the link neither is a direct peer
    /// of the other; after, each is.
    #[test]
    fn connect_links_two_offline_nodes_and_marks_a_direct_peer() {
        let (b, b_npub) = spawn("127.0.0.1:0", "fips-test-nearby-b");
        let (a, a_npub) = spawn("127.0.0.1:0", "fips-test-nearby-a");
        let b_port = udp_port_on(&b.control).expect("b's udp port");
        assert!(!is_direct_peer(&a.control, &b_npub), "control: no link before connect");
        assert_eq!(connect_on(&a.control, &b_npub, "192.168.1.9:1"), ERR_CONFIG, "a LAN address is refused");
        assert_eq!(connect_on(&a.control, "npub1nope", &format!("127.0.0.1:{b_port}")), ERR_BAD_NPUB);
        assert_eq!(connect_on(&a.control, &b_npub, &format!("127.0.0.1:{b_port}")), 0);
        let end = Instant::now() + Duration::from_secs(15);
        while Instant::now() < end && !(is_direct_peer(&a.control, &b_npub) && is_direct_peer(&b.control, &a_npub)) {
            std::thread::sleep(Duration::from_millis(100));
        }
        assert_eq!(mesh_peers(&a.control).unwrap(), vec![b_npub.clone()], "a links b");
        assert_eq!(mesh_peers(&b.control).unwrap(), vec![a_npub.clone()], "b links a");
        assert!(!is_direct_peer(&a.control, &Identity::generate().npub()), "a stranger is not a direct peer");
        // connect_local refuses loopback, and takes a LAN address as a path candidate.
        assert_eq!(connect_local_on(&a.control, &b_npub, &format!("127.0.0.1:{b_port}")), ERR_CONFIG);
        assert_eq!(connect_local_on(&a.control, "npub1nope", "192.168.49.1:4242"), ERR_BAD_NPUB);
        assert_eq!(connect_local_on(&a.control, &b_npub, "8.8.8.8:4242"), ERR_CONFIG);
        // A second connect for a live peer is not an error (path candidate).
        assert_eq!(connect_on(&a.control, &b_npub, &format!("127.0.0.1:{b_port}")), 0);
        for n in [a, b] {
            let _ = n.stop.send(());
            let _ = n.thread.join();
        }
    }
}
