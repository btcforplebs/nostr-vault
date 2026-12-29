//! libnvfipsnode: sites served through FIPS Node, the separate app that runs this phone's one FIPS node.
//!
//! FIPS Node gives an app its packets on a socket (`org.fips.IFipsNode.attach`): one IPv6 packet per message, to and
//! from the node's own mesh address. [`Pipe`] runs a TCP/IP stack on that and hands each visitor of an open port to
//! one local server. Which ports are open is FIPS Node's to say too (`listen`): it drops packets for any other.
//!
//! Only [`Pipe::serve`] opens a port, a visitor only ever reaches the server named there, and nothing dials out.

use std::collections::HashMap;
use std::io;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::os::fd::OwnedFd;
use std::time::Duration;

use fips_host::LocalIdentity;
use fips_host::netstack::{Config, Netstack, TcpListener, TcpStream as MeshStream};
use tokio::io::{AsyncWriteExt, copy, split};
use tokio::net::TcpStream;
use tokio::runtime::Runtime;
use tokio::task::{JoinHandle, JoinSet};

#[cfg(target_os = "android")]
mod jni_api;
mod packets;

/// Visitors' connections at once, all sites together, and from one address.
const MAX_OPEN: usize = 128;
const MAX_OPEN_PER_VISITOR: usize = 16;
/// Longest a visitor's connection lives. The server's own limit (NsiteServer) is a little shorter.
const MAX_LIFETIME: Duration = Duration::from_secs(310);
/// After the reply was sent, how long a visitor may keep its side open.
const AFTER_REPLY: Duration = Duration::from_secs(5);

/// Nostr Vault's end of FIPS Node's packet socket, with the ports served on it. Dropping it closes everything.
pub struct Pipe {
    me: LocalIdentity,
    served: HashMap<u16, JoinHandle<()>>,
    // Dropped in this order: the packet threads, then the stack, then its runtime.
    packets: packets::Threads,
    stack: Netstack,
    rt: Option<Runtime>,
}

impl Pipe {
    /// A stack on `fd`, answering for the node's mesh address `addr`.
    pub fn open(fd: OwnedFd, addr: Ipv6Addr) -> io::Result<Self> {
        if addr.octets()[0] != 0xfd {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "not a mesh address"));
        }
        let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(1).thread_name("nsite-mesh").enable_all().build()?;
        let (out, out_rx) = packets::queue();
        let config = Config {
            max_sockets: MAX_OPEN,
            dial_reserve: 0,
            per_peer: MAX_OPEN_PER_VISITOR,
            ..Config::new(addr)
        };
        let stack = Netstack::start(config, Box::new(move |packet| drop(out.try_send(packet))), rt.handle());
        let packets = {
            let stack = stack.clone();
            packets::Threads::start(fd, move |packet| drop(stack.offer(packet)), out_rx)?
        };
        Ok(Self { me: LocalIdentity::from_parts("", addr), served: HashMap::new(), packets, stack, rt: Some(rt) })
    }

    /// FIPS Node closed its end: it stopped, was updated, or no longer shares its node.
    pub fn is_closed(&self) -> bool {
        self.packets.is_closed()
    }

    /// Hands every visitor of `port` to the server on 127.0.0.1:`local`. A port already served moves to `local`.
    pub fn serve(&mut self, port: u16, local: u16) -> io::Result<()> {
        if port == 0 || local == 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "port 0"));
        }
        self.unserve(port);
        let listener = self.stack.bind(&self.me, port)?;
        let task = self.rt().spawn(visitors(listener, local));
        self.served.insert(port, task);
        Ok(())
    }

    /// Shuts `port` and cuts its visitors, also one in the middle of a file. The port is free once this returns.
    pub fn unserve(&mut self, port: u16) {
        if let Some(task) = self.served.remove(&port) {
            task.abort();
            let _ = self.rt().block_on(task);
        }
    }

    fn rt(&self) -> &Runtime {
        self.rt.as_ref().expect("taken only by drop")
    }
}

impl Drop for Pipe {
    fn drop(&mut self) {
        for port in self.served.keys().copied().collect::<Vec<_>>() {
            self.unserve(port);
        }
        if let Some(rt) = self.rt.take() {
            rt.shutdown_background();
        }
    }
}

/// Every visitor of one port. They end with this task.
async fn visitors(listener: TcpListener, local: u16) {
    let mut open = JoinSet::new();
    loop {
        tokio::select! {
            visitor = listener.accept() => match visitor {
                Ok((stream, _)) => {
                    open.spawn(tokio::time::timeout(MAX_LIFETIME, splice(stream, local)));
                }
                Err(_) => return,
            },
            Some(_) = open.join_next() => {}
        }
    }
}

/// One visitor and the local server, both ways, until the reply is through.
async fn splice(visitor: MeshStream, local: u16) {
    let Ok(server) = TcpStream::connect((Ipv4Addr::LOCALHOST, local)).await else { return };
    let (mut from_visitor, mut to_visitor) = split(visitor);
    let (mut from_server, mut to_server) = server.into_split();
    let request = async {
        let _ = copy(&mut from_visitor, &mut to_server).await;
        let _ = to_server.shutdown().await;
    };
    let reply = async {
        let _ = copy(&mut from_server, &mut to_visitor).await;
        let _ = to_visitor.shutdown().await;
    };
    tokio::pin!(request, reply);
    tokio::select! {
        _ = &mut reply => { let _ = tokio::time::timeout(AFTER_REPLY, request).await; }
        // A visitor may close its side after asking; the reply still goes out.
        _ = &mut request => reply.await,
    }
}
