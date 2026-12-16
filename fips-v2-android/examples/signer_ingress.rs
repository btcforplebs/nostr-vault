//! Test client for the FIPS-only NIP-46 signer: starts this crate's engine
//! with no Nostr (`nostr_off`, loopback UDP), reaches the signer's node at the
//! given address (`signer_ingress`), prints the loopback URL base, and stays
//! up until stdin closes.
//!
//!     cargo run --example signer_ingress -- <signer-node-npub> <host:port>
use std::io::Read;

fn main() {
    let mut args = std::env::args().skip(1);
    let (npub, addr) = (args.next().expect("node npub"), args.next().expect("host:port"));
    nvfips::init_logging();
    let opts: nvfips::StartOptions = serde_json::from_value(serde_json::json!({
        "nostr_off": true, "udp_bind": "127.0.0.1"
    }))
    .unwrap();
    nvfips::start(&nvfips::generate_nsec(), &opts).expect("start");
    let mut url = None;
    for _ in 0..30 {
        match nvfips::signer_ingress(&npub, std::slice::from_ref(&addr)) {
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
