//! Test client for the FIPS-only NIP-46 signer: starts this crate's engine
//! with no Nostr (`nostr_off`), reaches the signer (`signer_ingress_port`),
//! prints the loopback URL base, and stays up until stdin closes.
//!
//! Older link (`fips_addr`, signer on mesh port 80), loopback UDP only:
//!
//!     cargo run --example signer_ingress -- <signer-node-npub> <host:port>
//!
//! Port link (`fips_port`, node found by npub through the public seeds):
//!
//!     cargo run --example signer_ingress -- <signer-node-npub> --port 4846
use std::io::Read;

fn main() {
    let mut args = std::env::args().skip(1);
    let npub = args.next().expect("node npub");
    let second = args.next().expect("host:port or --port <n>");
    let (addrs, port, opts) = if second == "--port" {
        let port: u16 = args.next().expect("port").parse().expect("port number");
        (Vec::new(), port, serde_json::json!({ "nostr_off": true, "public_seeds": true }))
    } else {
        (vec![second], 80, serde_json::json!({ "nostr_off": true, "udp_bind": "127.0.0.1" }))
    };
    nvfips::init_logging();
    let opts: nvfips::StartOptions = serde_json::from_value(opts).unwrap();
    nvfips::start(&nvfips::generate_nsec(), &opts).expect("start");
    let mut url = None;
    // Found by npub, a fresh node first needs its place in the tree: allow 60 s.
    for _ in 0..120 {
        match nvfips::signer_ingress_port(&npub, &addrs, port) {
            Ok(u) => {
                url = Some(u);
                break;
            }
            Err(e) => {
                eprintln!("signer_ingress: {e}, retrying");
                std::thread::sleep(std::time::Duration::from_millis(500));
            }
        }
    }
    println!("{}", url.expect("no route to the signer"));
    let _ = std::io::stdin().read_to_end(&mut Vec::new());
    nvfips::stop();
}
