//! Device check of the library path the app uses: start, export a port,
//! print the status, run until killed.
//!   share <peer-npub> <local-port> [--lan] [--file <path>] [--read] [--relay <url>]... [--own <npub>]...
//! With --file, also serves <path> over plain HTTP on 127.0.0.1:<local-port>,
//! so a phone can be tested without anything else listening on it.
//! With --read, also opens the peer's share on a loopback port (printed), and
//! prints the status every 10 s.
//! With --no-peers, starts with an empty peer list: --read then has to add
//! the peer at runtime, the way the app reaches a vault it was not told about.
//! With --own, starts in own-devices mode, as the Mac app does: only those
//! npubs reach the shared port. Add --strangers <port> to let everyone else
//! reach <port> (Haven's mesh door in the app), capped, as the Mac app does;
//! they need --seeds (both ends) to find it.
//! With --static <npub>@<host:port>, Nostr is off and that peer is dialed at
//! a fixed address; --bind <ip> and --udp-port <n> pin this node's UDP
//! socket. Two of these on loopback link with no relay at all (sim and
//! emulator checks).
use std::io::{Read, Write};

fn serve_file(port: u16, path: String) {
    let listener = std::net::TcpListener::bind(("127.0.0.1", port)).expect("bind file server");
    for stream in listener.incoming().flatten() {
        let path = path.clone();
        std::thread::spawn(move || {
            let mut stream = stream;
            let mut req = [0u8; 2048];
            let n = stream.read(&mut req).unwrap_or(0);
            let head = String::from_utf8_lossy(&req[..n]);
            let body = if head.starts_with("GET /blob") {
                std::fs::read(&path).unwrap_or_default()
            } else {
                b"hello-nvfips\n".to_vec()
            };
            let _ = write!(
                stream,
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            let _ = stream.write_all(&body);
        });
    }
}

fn main() {
    nvfips::init_logging();
    let args: Vec<String> = std::env::args().collect();
    let port: u16 = args[2].parse().unwrap();
    if let Some(i) = args.iter().position(|a| a == "--file") {
        let path = args[i + 1].clone();
        std::thread::spawn(move || serve_file(port, path));
    }
    let opts = nvfips::StartOptions {
        peers: if args.iter().any(|a| a == "--no-peers" || a == "--static") { Vec::new() } else { vec![args[1].clone()] },
        lan: args.iter().any(|a| a == "--lan"),
        relays: args.windows(2).filter(|w| w[0] == "--relay").map(|w| w[1].clone()).collect(),
        own_devices: args.windows(2).filter(|w| w[0] == "--own").map(|w| w[1].clone()).collect(),
        strangers_port: args
            .windows(2)
            .find(|w| w[0] == "--strangers")
            .map_or(0, |w| w[1].parse().expect("--strangers <port>")),
        public_seeds: args.iter().any(|a| a == "--seeds"),
        static_peers: args
            .windows(2)
            .filter(|w| w[0] == "--static")
            .map(|w| {
                let (npub, addr) = w[1].split_once('@').expect("--static <npub>@<host:port>");
                nvfips::StaticPeer { npub: npub.into(), addr: addr.into() }
            })
            .collect(),
        nostr_off: args.iter().any(|a| a == "--static"),
        udp_bind: args.windows(2).find(|w| w[0] == "--bind").map_or(String::new(), |w| w[1].clone()),
        udp_port: args
            .windows(2)
            .find(|w| w[0] == "--udp-port")
            .map_or(0, |w| w[1].parse().expect("--udp-port <n>")),
        ..Default::default()
    };
    let nsec_path = std::env::var("NVFIPS_NSEC").unwrap_or_else(|_| "/tmp/nvfips-share.nsec".into());
    let nsec_path = std::path::Path::new(&nsec_path);
    let nsec = std::fs::read_to_string(nsec_path).unwrap_or_else(|_| {
        let n = nvfips::generate_nsec();
        std::fs::write(nsec_path, &n).unwrap();
        n
    });
    nvfips::start(nsec.trim(), &opts).expect("start");
    assert_eq!(nvfips::export(port), 0);
    if args.iter().any(|a| a == "--read") {
        let url = nvfips::ingress(&args[1]).unwrap_or_else(|code| panic!("ingress: {code}"));
        // A dev console: the token is printed so curl can use it. The app never does this.
        println!("reading {} at {url}/<path>", args[1]);
    }
    println!("{}", nvfips::status_json());
    loop {
        std::thread::sleep(std::time::Duration::from_secs(10));
        println!("{}", nvfips::status_json());
    }
}
