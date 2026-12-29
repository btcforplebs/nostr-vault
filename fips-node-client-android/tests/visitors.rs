//! A visitor on the mesh, FIPS Node's packet socket between, and a server on 127.0.0.1.

use std::collections::HashSet;
use std::io::{Read, Write};
use std::net::{Ipv6Addr, SocketAddrV6, TcpListener};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use fips_host::LocalIdentity;
use fips_host::netstack::{Config, Netstack};
use nvfipsnode::Pipe;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::runtime::Runtime;

const NODE: Ipv6Addr = Ipv6Addr::new(0xfd01, 0, 0, 0, 0, 0, 0, 1);
const VISITOR: Ipv6Addr = Ipv6Addr::new(0xfd02, 0, 0, 0, 0, 0, 0, 2);
const WAIT: Duration = Duration::from_secs(10);

/// FIPS Node's side: packets go to and from a visitor's stack, inbound only for the ports the node opened.
struct Node {
    rt: Runtime,
    visitor: Netstack,
    ours: Arc<OwnedFd>,
    open: Arc<Mutex<HashSet<u16>>>,
}

fn pair() -> (OwnedFd, OwnedFd) {
    #[cfg(target_os = "linux")]
    let kind = libc::SOCK_SEQPACKET;
    #[cfg(not(target_os = "linux"))]
    let kind = libc::SOCK_DGRAM;
    let mut fds = [0; 2];
    unsafe {
        assert_eq!(libc::socketpair(libc::AF_UNIX, kind, 0, fds.as_mut_ptr()), 0);
        for fd in fds {
            let size: libc::c_int = 256 * 1024;
            for opt in [libc::SO_SNDBUF, libc::SO_RCVBUF] {
                libc::setsockopt(fd, libc::SOL_SOCKET, opt, (&size as *const libc::c_int).cast(), 4);
            }
        }
        (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1]))
    }
}

fn node(ports: &[u16]) -> (Node, Pipe) {
    let (ours, theirs) = pair();
    let ours = Arc::new(ours);
    let open = Arc::new(Mutex::new(ports.iter().copied().collect::<HashSet<_>>()));
    let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().unwrap();
    let (out, gate) = (ours.clone(), open.clone());
    let visitor = Netstack::start(
        Config::new(VISITOR),
        Box::new(move |p| {
            if gate.lock().unwrap().contains(&u16::from_be_bytes([p[42], p[43]])) {
                unsafe { libc::send(out.as_raw_fd(), p.as_ptr().cast(), p.len(), libc::MSG_DONTWAIT) };
            }
        }),
        rt.handle(),
    );
    let (from, to) = (ours.clone(), visitor.clone());
    std::thread::spawn(move || {
        let mut buf = [0u8; 2048];
        loop {
            let n = unsafe { libc::recv(from.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len(), 0) };
            if n <= 0 {
                return;
            }
            let _ = to.offer(buf[..n as usize].to_vec());
        }
    });
    (Node { rt, visitor, ours, open }, Pipe::open(theirs, NODE).unwrap())
}

impl Node {
    /// What a visitor gets for `ask` on `port`; `None` when it can't connect.
    fn visit(&self, port: u16, ask: &str) -> Option<Vec<u8>> {
        let me = LocalIdentity::from_parts("", VISITOR);
        self.rt.block_on(async {
            tokio::time::timeout(WAIT, async {
                let mut s = tokio::time::timeout(Duration::from_secs(3), self.visitor.connect(&me, SocketAddrV6::new(NODE, port, 0, 0)))
                    .await.ok()?.ok()?;
                s.write_all(ask.as_bytes()).await.ok()?;
                let mut got = Vec::new();
                let _ = s.read_to_end(&mut got).await;
                Some(got)
            })
            .await
            .expect("no answer in time")
        })
    }
}

/// Answers each connection's first line with `name`, the line, and `extra` more bytes.
fn server(name: &'static str, extra: usize) -> u16 {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            std::thread::spawn(move || {
                let mut buf = [0u8; 512];
                let n = s.read(&mut buf).unwrap_or(0);
                let _ = s.write_all(format!("{name} {}", String::from_utf8_lossy(&buf[..n])).as_bytes());
                let _ = s.write_all(&vec![7u8; extra]);
            });
        }
    });
    port
}

#[test]
fn each_port_reaches_its_own_server_and_no_other_port_answers() {
    let (node, mut pipe) = node(&[8080, 12001, 12002]);
    pipe.serve(8080, server("root", 0)).unwrap();
    pipe.serve(12001, server("blog", 0)).unwrap();
    assert_eq!(node.visit(8080, "hi").unwrap(), b"root hi");
    assert_eq!(node.visit(12001, "hi").unwrap(), b"blog hi");
    // Open at the node, served by nobody.
    assert_eq!(node.visit(12002, "hi"), None);
}

#[test]
fn a_big_file_arrives_whole() {
    let (node, mut pipe) = node(&[8080]);
    pipe.serve(8080, server("big", 3_000_000)).unwrap();
    let got = node.visit(8080, "x").unwrap();
    assert_eq!(got.len(), "big x".len() + 3_000_000);
    assert!(got[5..].iter().all(|b| *b == 7));
}

#[test]
fn a_shut_port_answers_nobody_and_opens_again_at_once() {
    let (node, mut pipe) = node(&[8080, 12001]);
    pipe.serve(8080, server("one", 0)).unwrap();
    pipe.serve(12001, server("two", 0)).unwrap();
    pipe.unserve(8080);
    assert_eq!(node.visit(8080, "hi"), None);
    assert_eq!(node.visit(12001, "hi").unwrap(), b"two hi");
    for _ in 0..20 {
        pipe.serve(8080, server("again", 0)).unwrap();
        assert_eq!(node.visit(8080, "hi").unwrap(), b"again hi");
        pipe.unserve(8080);
    }
}

#[test]
fn shutting_a_port_cuts_a_visitor_that_waits() {
    let (node, mut pipe) = node(&[8080]);
    // Never answers.
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    pipe.serve(8080, l.local_addr().unwrap().port()).unwrap();
    std::thread::scope(|s| {
        let waiting = s.spawn(|| node.visit(8080, "hi"));
        let _held = l.accept().unwrap();
        pipe.unserve(8080);
        assert_eq!(waiting.join().unwrap().unwrap(), b"");
    });
}

#[test]
fn a_node_that_goes_away_shows() {
    let (node, pipe) = node(&[8080]);
    assert!(!pipe.is_closed());
    // The reader thread holds a clone, so shut the socket itself.
    unsafe { libc::shutdown(node.ours.as_raw_fd(), libc::SHUT_RDWR) };
    drop(node.open);
    let node_fd = node.ours;
    drop(node.visitor);
    node.rt.shutdown_background();
    drop(node_fd);
    let start = std::time::Instant::now();
    while !pipe.is_closed() {
        assert!(start.elapsed() < WAIT, "never noticed");
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn only_a_mesh_address() {
    assert!(Pipe::open(pair().0, "::1".parse().unwrap()).is_err());
}
