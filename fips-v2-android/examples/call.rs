//! Device check of the call door: two of these, one per end, each with a
//! throwaway key, ping each other's door through a direct punch.
//!   call <nsec-file> <peer-npub> <call-id> [--dial] [--seconds N]
//! Prints this node's npub first (hand it to the other end), the call
//! status every 2 s, and each datagram that came through. Ends with
//! call_revoke and the node's `call_grants`, which must then be empty.
use std::net::UdpSocket;
use std::time::{Duration, Instant};

const RELAYS: [&str; 3] = ["wss://relay.nostr.net", "wss://nostr.bitcoiner.social", "wss://relay.btcforplebs.com"];

fn main() {
    nvfips::init_logging();
    let args: Vec<String> = std::env::args().collect();
    if args[1] == "--npub" {
        let nsec = std::fs::read_to_string(&args[2]).unwrap_or_else(|_| {
            let n = nvfips::generate_nsec();
            std::fs::write(&args[2], &n).unwrap();
            n
        });
        let secret = fips::identity::decode_nsec(nsec.trim()).unwrap();
        println!("{}", fips::identity::Identity::from_secret_key(secret).npub());
        return;
    }
    let (nsec_path, peer, call_id) = (&args[1], &args[2], &args[3]);
    let dial = args.iter().any(|a| a == "--dial");
    let seconds: u64 = args.windows(2).find(|w| w[0] == "--seconds").map_or(60, |w| w[1].parse().unwrap());
    let nsec = std::fs::read_to_string(nsec_path).unwrap_or_else(|_| {
        let n = nvfips::generate_nsec();
        std::fs::write(nsec_path, &n).unwrap();
        n
    });
    // Own-devices mode with one unrelated throwaway device, as the app runs.
    let own = fips::identity::Identity::generate().npub();
    let opts = nvfips::StartOptions {
        relays: RELAYS.iter().map(|r| r.to_string()).collect(),
        own_devices: vec![own],
        ..Default::default()
    };
    nvfips::start(nsec.trim(), &opts).expect("start");
    println!("STATUS {}", nvfips::status_json());
    // Let the advert publish before the other side dials.
    std::thread::sleep(Duration::from_secs(8));
    println!("ALLOW {:?}", nvfips::call::call_allow(peer, call_id, dial));
    let port = nvfips::call::call_open(call_id).expect("open");
    let app = UdpSocket::bind("127.0.0.1:0").unwrap();
    app.set_read_timeout(Some(Duration::from_millis(500))).unwrap();
    let door = format!("127.0.0.1:{port}");
    let end = Instant::now() + Duration::from_secs(seconds);
    let mut n = 0u32;
    let mut last = Instant::now() - Duration::from_secs(5);
    let mut buf = [0u8; 2048];
    while Instant::now() < end {
        n += 1;
        let _ = app.send_to(format!("ping {n} from {}", if dial { "caller" } else { "callee" }).as_bytes(), &door);
        if let Ok((len, _)) = app.recv_from(&mut buf) {
            println!("GOT {}", String::from_utf8_lossy(&buf[..len]));
        }
        if last.elapsed() >= Duration::from_secs(2) {
            last = Instant::now();
            println!("CALLS {}", nvfips::call::calls_json());
        }
    }
    println!("REVOKE {}", nvfips::call::call_revoke(call_id));
    println!("AFTER {}", nvfips::call::calls_json());
    println!("STATUS {}", nvfips::status_json());
    nvfips::stop();
}
