//! The fixed mesh UDP port. A box or Mac listens on [`BOX_UDP_PORT`] so its
//! owner can open one port in a firewall (Start9 publishes the same one). If
//! another program already holds the wanted port, the engine falls back to a
//! port the OS picks and logs it, rather than run with no UDP at all: the
//! node only warns when its UDP transport fails to bind. With
//! `udp_port_strict` it fails instead.

use std::time::Duration;

use anyhow::{Result, bail};

use crate::StartOptions;

/// The mesh UDP port a box (Linux, Umbrel, Start9) or Mac uses by default.
pub const BOX_UDP_PORT: u16 = 47821;

/// Tries before a port counts as taken. Our own engine is the usual holder
/// right after `stop()`: the fork's per-peer sockets share the port with
/// SO_REUSEPORT and their drain threads are detached, so they let go a moment
/// later. About 2 s covers that without holding up a real conflict for long.
const PROBE_TRIES: u32 = 10;
const PROBE_GAP: Duration = Duration::from_millis(200);

/// Whether `port` can be bound now, retried [`PROBE_TRIES`] times `gap` apart.
/// The probe binds without SO_REUSEPORT, so a port held by another engine
/// (which sets it) counts as taken too.
fn bindable(port: u16, gap: Duration) -> std::io::Result<()> {
    let mut tries = 1;
    loop {
        match std::net::UdpSocket::bind((std::net::Ipv4Addr::UNSPECIFIED, port)) {
            Ok(_) => return Ok(()),
            Err(e) if tries >= PROBE_TRIES => return Err(e),
            Err(_) => {
                tries += 1;
                std::thread::sleep(gap);
            }
        }
    }
}

/// `opts` with `udp_port` 0 when the wanted port cannot be bound; None keeps
/// `opts` as they are (0 already, or the port is free). Err when the port is
/// taken and `udp_port_strict` is set.
pub(crate) fn fallback(opts: &StartOptions) -> Result<Option<StartOptions>> {
    fallback_with_gap(opts, PROBE_GAP)
}

fn fallback_with_gap(opts: &StartOptions, gap: Duration) -> Result<Option<StartOptions>> {
    let want = opts.udp_port;
    if want == 0 {
        return Ok(None);
    }
    match bindable(want, gap) {
        Ok(()) => Ok(None),
        Err(e) if opts.udp_port_strict => {
            bail!("mesh UDP port {want} is taken by another program ({e}); free it or pick another port")
        }
        Err(e) => {
            tracing::warn!(port = want, error = %e, "mesh UDP port is taken; using a random port instead");
            Ok(Some(StartOptions { udp_port: 0, ..opts.clone() }))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FAST: Duration = Duration::from_millis(1);

    #[test]
    fn a_free_port_is_kept() {
        let free = std::net::UdpSocket::bind("0.0.0.0:0").unwrap().local_addr().unwrap().port();
        assert!(fallback_with_gap(&StartOptions { udp_port: free, ..Default::default() }, FAST).unwrap().is_none());
    }

    #[test]
    fn random_stays_random() {
        assert!(fallback(&StartOptions::default()).unwrap().is_none());
    }

    #[test]
    fn a_taken_port_falls_back_to_random() {
        let holder = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
        let port = holder.local_addr().unwrap().port();
        let opts = StartOptions { udp_port: port, lan: true, own_devices: vec!["x".into()], ..Default::default() };
        let out = fallback_with_gap(&opts, FAST).unwrap().expect("taken port must fall back");
        assert_eq!(out.udp_port, 0);
        assert!(out.lan && out.own_devices == opts.own_devices, "everything else is kept");
    }

    #[test]
    fn a_taken_port_fails_when_strict() {
        let holder = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
        let port = holder.local_addr().unwrap().port();
        let opts = StartOptions { udp_port: port, udp_port_strict: true, ..Default::default() };
        let Err(err) = fallback_with_gap(&opts, FAST) else { panic!("strict must not fall back") };
        assert!(err.to_string().contains(&port.to_string()));
    }

    #[test]
    fn a_port_let_go_during_the_retries_is_kept() {
        // Our own engine's sockets right after stop(): held, then released.
        let holder = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
        let port = holder.local_addr().unwrap().port();
        let release = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(300));
            drop(holder);
        });
        let opts = StartOptions { udp_port: port, udp_port_strict: true, ..Default::default() };
        assert!(fallback(&opts).unwrap().is_none(), "the port came free within the retries");
        release.join().unwrap();
    }

    #[test]
    fn a_port_held_with_reuseport_is_taken_too() {
        use socket2::{Domain, Protocol, Socket, Type};
        let s = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP)).unwrap();
        s.set_reuse_address(true).unwrap();
        s.set_reuse_port(true).unwrap();
        s.bind(&"0.0.0.0:0".parse::<std::net::SocketAddr>().unwrap().into()).unwrap();
        let port = s.local_addr().unwrap().as_socket().unwrap().port();
        assert!(fallback_with_gap(&StartOptions { udp_port: port, ..Default::default() }, FAST).unwrap().is_some());
    }
}
