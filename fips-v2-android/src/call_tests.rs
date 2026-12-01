use super::*;

fn a(s: &str) -> Ipv6Addr {
    s.parse().unwrap()
}

#[test]
fn packet_round_trips_with_a_valid_checksum() {
    let (me, peer) = (a("fd11::1"), a("fd22::2"));
    let pkt = udp_packet(peer, me, b"rtp!");
    assert_eq!(pkt.len(), 40 + 8 + 4);
    assert_eq!(udp_payload(&pkt, me), Some(&b"rtp!"[..]));
    // Summing the pseudo-header and the UDP part, checksum included, gives
    // all ones when the checksum is right.
    assert_eq!(checksum(peer, me, &pkt[40..]), 0xffff);
    let odd = udp_packet(peer, me, b"odd");
    assert_eq!(checksum(peer, me, &odd[40..]), 0xffff, "odd length pads with zero");
}

#[test]
fn only_udp_to_the_call_port_and_to_me_is_media() {
    let (me, peer) = (a("fd11::1"), a("fd22::2"));
    let good = udp_packet(peer, me, b"x");
    assert!(udp_payload(&good, a("fd11::9")).is_none(), "another destination");
    let mut tcp = good.clone();
    tcp[6] = 6;
    assert!(udp_payload(&tcp, me).is_none(), "not UDP");
    let mut port = good.clone();
    port[42..44].copy_from_slice(&80u16.to_be_bytes());
    assert!(udp_payload(&port, me).is_none(), "another port");
    assert!(udp_payload(&good[..good.len() - 1], me).is_none(), "truncated");
    let mut long = good.clone();
    long[44..46].copy_from_slice(&200u16.to_be_bytes());
    assert!(udp_payload(&long, me).is_none(), "UDP length past the packet");
    let mut v4 = good;
    v4[0] = 0x45;
    assert!(udp_payload(&v4, me).is_none());
}

#[test]
fn link_state_goes_direct_or_fails_with_a_reason() {
    let punching = (CallState::Punching, None);
    let early = Duration::from_secs(3);
    assert_eq!(next_state(punching, false, early), punching);
    assert_eq!(next_state(punching, true, early), (CallState::Direct, None));
    assert_eq!(
        next_state(punching, false, PUNCH_DEADLINE),
        (CallState::Failed, Some("no direct path")),
        "no seed fallback: a punch that never went direct fails"
    );
    let direct = (CallState::Direct, None);
    assert_eq!(next_state(direct, true, Duration::from_secs(600)), direct);
    assert_eq!(next_state(direct, false, early), (CallState::Failed, Some("connection lost")));
    let failed = (CallState::Failed, Some("connection lost"));
    assert_eq!(next_state(failed, true, early), failed, "failed stays failed");
}

#[test]
fn bucket_caps_a_burst_at_one_second() {
    let b = Bucket::new(1000);
    assert!(b.take(600));
    assert!(b.take(400));
    assert!(!b.take(100), "the second's worth is spent");
}

/// A call opened without a node, for the door's packet paths.
fn open_for_test(me: Ipv6Addr, peer: Ipv6Addr, state: CallState) -> (Arc<Live>, tokio::sync::mpsc::Receiver<Vec<u8>>) {
    let (to_mesh, from_door) = tokio::sync::mpsc::channel(16);
    let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
    sock.set_read_timeout(Some(POLL)).unwrap();
    let port = sock.local_addr().unwrap().port();
    let live = Arc::new(Live {
        call_id: "c1".into(),
        npub: "npub1test".into(),
        peer,
        me,
        max_payload: 1155,
        to_mesh,
        sock,
        port,
        app: Mutex::new(None),
        state: Mutex::new((state, None)),
        started: Instant::now(),
        stop: AtomicBool::new(false),
        rx: AtomicU64::new(0),
        tx: AtomicU64::new(0),
        dropped: AtomicU64::new(0),
        rate_in: Bucket::new(RATE),
        rate_out: Bucket::new(RATE),
    });
    *lock(&CALL) = Some(Open { live: live.clone(), thread: None });
    (live, from_door)
}

/// The door's global slot is shared, so its tests run one at a time.
static SERIAL: Mutex<()> = Mutex::new(());

#[test]
fn media_moves_only_while_direct_and_only_with_the_call_peer() {
    let _one = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
    let (me, peer, other) = (a("fd11::1"), a("fd22::2"), a("fd33::3"));
    let (live, mut to_mesh) = open_for_test(me, peer, CallState::Punching);
    let app = UdpSocket::bind("127.0.0.1:0").unwrap();
    app.set_read_timeout(Some(Duration::from_millis(300))).unwrap();
    let door: SocketAddr = format!("127.0.0.1:{}", live.port).parse().unwrap();

    // Punching: the app's packet is dropped, nothing reaches the mesh.
    app.send_to(b"early", door).unwrap();
    let (n, from) = live.sock.recv_from(&mut [0u8; 64]).unwrap();
    send_out(&live, &b"early"[..n], from);
    assert!(to_mesh.try_recv().is_err(), "nothing leaves before the link is direct");
    // The peer's media before direct is taken (not given to strangers) and dropped.
    assert!(take(peer, &udp_packet(peer, me, b"in")));
    assert!(app.recv_from(&mut [0u8; 64]).is_err());

    *live.state.lock().unwrap() = (CallState::Direct, None);
    send_out(&live, b"out", from);
    let pkt = to_mesh.try_recv().expect("direct: out to the mesh");
    assert_eq!(udp_payload(&pkt, peer), Some(&b"out"[..]));
    assert_eq!(&pkt[8..24], &me.octets(), "from this node's mesh address");

    assert!(take(peer, &udp_packet(peer, me, b"in")));
    let mut buf = [0u8; 64];
    let (n, _) = app.recv_from(&mut buf).expect("direct: in to the app");
    assert_eq!(&buf[..n], b"in");

    // Anyone else, or another port, is not the door's: it goes on to the
    // strangers' stack as before.
    assert!(!take(other, &udp_packet(other, me, b"x")));
    let mut tcp = udp_packet(peer, me, b"x");
    tcp[6] = 6;
    assert!(!take(peer, &tcp));

    // A second loopback sender cannot feed the call.
    let intruder = UdpSocket::bind("127.0.0.1:0").unwrap();
    send_out(&live, b"spoof", intruder.local_addr().unwrap());
    assert!(to_mesh.try_recv().is_err());
    // Too big for the mesh MTU: dropped, not split.
    send_out(&live, &[0u8; 1156], from);
    assert!(to_mesh.try_recv().is_err());

    *live.state.lock().unwrap() = (CallState::Failed, Some("connection lost"));
    send_out(&live, b"late", from);
    assert!(to_mesh.try_recv().is_err(), "failed: nothing leaves");
    let json = calls_json();
    assert!(json.contains("\"state\":\"failed\"") && json.contains("connection lost"), "{json}");

    *lock(&CALL) = None;
    assert_eq!(calls_json(), "{\"calls\":[]}");
    assert!(!take(peer, &udp_packet(peer, me, b"in")), "no call: not the door's");
}

#[test]
fn call_api_needs_a_running_node() {
    let _one = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
    let npub = fips::identity::Identity::generate().npub();
    assert_eq!(call_allow(&npub, "c1", true), Err(crate::ERR_NOT_RUNNING));
    assert_eq!(call_allow("npub1nope", "c1", true), Err(crate::ERR_BAD_NPUB));
    assert_eq!(call_open("c1"), Err(ERR_NO_CALL));
    assert_eq!(call_revoke("c1"), 0, "revoke is always safe");
}
