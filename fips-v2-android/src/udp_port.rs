//! The fixed mesh UDP port. A box or Mac listens on [`BOX_UDP_PORT`] so its
//! owner can open one port in a firewall (Start9 publishes the same one). If
//! another program already holds the wanted port, the engine falls back to a
//! port the OS picks and logs it, rather than run with no UDP at all: the
//! node only warns when its UDP transport fails to bind.

use crate::StartOptions;

/// The mesh UDP port a box (Linux, Umbrel, Start9) or Mac uses by default.
pub const BOX_UDP_PORT: u16 = 47821;

/// `opts` with `udp_port` 0 when the wanted port cannot be bound; None keeps
/// `opts` as they are (0 already, or the port is free). The probe binds
/// without SO_REUSEPORT, so a port held by another engine (which sets it)
/// counts as taken too.
pub(crate) fn fallback(opts: &StartOptions) -> Option<StartOptions> {
    let want = opts.udp_port;
    if want == 0 {
        return None;
    }
    match std::net::UdpSocket::bind((std::net::Ipv4Addr::UNSPECIFIED, want)) {
        Ok(_) => None,
        Err(e) => {
            tracing::warn!(port = want, error = %e, "mesh UDP port is taken; using a random port instead");
            Some(StartOptions { udp_port: 0, ..opts.clone() })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_free_port_is_kept() {
        let free = std::net::UdpSocket::bind("0.0.0.0:0").unwrap().local_addr().unwrap().port();
        assert!(fallback(&StartOptions { udp_port: free, ..Default::default() }).is_none());
    }

    #[test]
    fn random_stays_random() {
        assert!(fallback(&StartOptions::default()).is_none());
    }

    #[test]
    fn a_taken_port_falls_back_to_random() {
        let holder = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
        let port = holder.local_addr().unwrap().port();
        let opts = StartOptions { udp_port: port, lan: true, own_devices: vec!["x".into()], ..Default::default() };
        let out = fallback(&opts).expect("taken port must fall back");
        assert_eq!(out.udp_port, 0);
        assert!(out.lan && out.own_devices == opts.own_devices, "everything else is kept");
    }

    #[test]
    fn a_port_held_with_reuseport_is_taken_too() {
        use socket2::{Domain, Protocol, Socket, Type};
        let s = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP)).unwrap();
        s.set_reuse_address(true).unwrap();
        s.set_reuse_port(true).unwrap();
        s.bind(&"0.0.0.0:0".parse::<std::net::SocketAddr>().unwrap().into()).unwrap();
        let port = s.local_addr().unwrap().as_socket().unwrap().port();
        assert!(fallback(&StartOptions { udp_port: port, ..Default::default() }).is_some());
    }
}
