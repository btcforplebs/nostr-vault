//! The packet socket FIPS Node hands over, moved by two threads. Android's is `SOCK_SEQPACKET`: one IPv6 packet per
//! message, and a closed peer reads as end of file. (macOS, for the tests, has only `SOCK_DGRAM`: `ECONNRESET`.)

use std::io;
use std::os::fd::{AsRawFd, OwnedFd, RawFd};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender, sync_channel};
use std::thread::JoinHandle;
use std::time::Duration;

/// How often a waiting thread looks whether it should stop.
const LOOK_MS: i32 = 250;
/// How long a packet waits for room before it is dropped. TCP sends it again.
const ROOM_MS: i32 = 50;
/// Mesh packets are far smaller; a longer message isn't one.
const MAX_PACKET: usize = 2048;
/// Packets waiting for the socket; more are dropped.
const QUEUE: usize = 1024;

#[cfg(any(target_os = "linux", target_os = "android"))]
const SEND_FLAGS: libc::c_int = libc::MSG_NOSIGNAL;
#[cfg(not(any(target_os = "linux", target_os = "android")))]
const SEND_FLAGS: libc::c_int = 0;

pub fn queue() -> (SyncSender<Vec<u8>>, Receiver<Vec<u8>>) {
    sync_channel(QUEUE)
}

/// Dropping it stops both threads, waits for them, and closes the socket.
pub struct Threads {
    stop: Arc<AtomicBool>,
    closed: Arc<AtomicBool>,
    threads: Vec<JoinHandle<()>>,
}

impl Threads {
    pub fn start(fd: OwnedFd, incoming: impl Fn(Vec<u8>) + Send + 'static, outgoing: Receiver<Vec<u8>>) -> io::Result<Self> {
        nonblocking(fd.as_raw_fd())?;
        let fd = Arc::new(fd);
        // Built first, so a second thread that won't start still stops the first one.
        let mut me = Self { stop: Arc::default(), closed: Arc::default(), threads: Vec::new() };
        let (socket, stop, closed) = (fd.clone(), me.stop.clone(), me.closed.clone());
        me.threads.push(std::thread::Builder::new().name("nsite-in".into()).spawn(move || {
            read(socket.as_raw_fd(), &stop, incoming);
            closed.store(true, Ordering::SeqCst);
        })?);
        let (stop, closed) = (me.stop.clone(), me.closed.clone());
        me.threads.push(std::thread::Builder::new().name("nsite-out".into()).spawn(move || {
            write(fd.as_raw_fd(), &stop, &closed, outgoing);
        })?);
        Ok(me)
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }
}

impl Drop for Threads {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        for t in self.threads.drain(..) {
            let _ = t.join();
        }
    }
}

fn nonblocking(fd: RawFd) -> io::Result<()> {
    // SAFETY: plain fcntl calls on a descriptor the caller owns.
    unsafe {
        let flags = libc::fcntl(fd, libc::F_GETFL);
        if flags < 0 || libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) < 0 {
            return Err(io::Error::last_os_error());
        }
        libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC);
    }
    Ok(())
}

/// Whether `fd` is ready for `events` within `ms`. An error or hang-up counts: the call that follows says which.
fn ready(fd: RawFd, events: libc::c_short, ms: i32) -> bool {
    let mut p = libc::pollfd { fd, events, revents: 0 };
    // SAFETY: one valid pollfd.
    unsafe { libc::poll(&mut p, 1, ms) > 0 }
}

fn try_again(e: &io::Error) -> bool {
    matches!(e.kind(), io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted)
}

/// Returns when told to stop, or when the other side is gone.
fn read(fd: RawFd, stop: &AtomicBool, incoming: impl Fn(Vec<u8>)) {
    let mut buf = [0u8; MAX_PACKET];
    while !stop.load(Ordering::SeqCst) {
        if !ready(fd, libc::POLLIN, LOOK_MS) {
            continue;
        }
        // SAFETY: `buf` is ours and as long as we say.
        let n = unsafe { libc::recv(fd, buf.as_mut_ptr().cast(), buf.len(), 0) };
        match n {
            0 => return,
            n if n < 0 => {
                if !try_again(&io::Error::last_os_error()) {
                    return;
                }
            }
            n if (n as usize) < MAX_PACKET => incoming(buf[..n as usize].to_vec()),
            _ => {} // cut short by the kernel: not a mesh packet
        }
    }
}

fn write(fd: RawFd, stop: &AtomicBool, closed: &AtomicBool, outgoing: Receiver<Vec<u8>>) {
    while !stop.load(Ordering::SeqCst) && !closed.load(Ordering::SeqCst) {
        let packet = match outgoing.recv_timeout(Duration::from_millis(LOOK_MS as u64)) {
            Ok(packet) => packet,
            Err(RecvTimeoutError::Timeout) => continue,
            Err(RecvTimeoutError::Disconnected) => return,
        };
        for _ in 0..2 {
            // SAFETY: `packet` is ours and as long as we say.
            let n = unsafe { libc::send(fd, packet.as_ptr().cast(), packet.len(), SEND_FLAGS) };
            if n >= 0 {
                break;
            }
            let e = io::Error::last_os_error();
            // macOS says ENOBUFS for a full datagram socket, and poll doesn't wait for it.
            if e.raw_os_error() == Some(libc::ENOBUFS) {
                std::thread::sleep(Duration::from_millis(1));
            } else if !try_again(&e) || !ready(fd, libc::POLLOUT, ROOM_MS) {
                break;
            }
        }
    }
}
