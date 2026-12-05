//! The vault npub the browser page gates on is the node's own key: the
//! datagram link reports it as its local address. A restart must keep it, or
//! every paired page refuses the vault. A real node (no Nostr, loopback UDP,
//! datagram API on a temp socket) is started twice as one identity, and the
//! link's npub read each time.
#![cfg(all(feature = "native", unix))]

use std::path::Path;
use std::time::Duration;

use fips::fips_core::identity::{decode_nsec, encode_nsec};
use fips::{Config, Identity, Node};
use web_relay_vault::native::NativeLink;

/// Run a node as `identity` with its datagram API at `sock`, connect a link
/// to `page`, and return the link's npub and the node's.
fn link_npub(identity: Identity, sock: &Path, page: &str) -> (String, String) {
    let yaml = format!(
        "node:\n  control:\n    enabled: false\n  native_api:\n    enabled: true\n    socket_path: {}\n  rendezvous:\n    nostr:\n      enabled: false\ndns:\n  enabled: false\ntransports:\n  udp:\n    bind_addr: \"127.0.0.1:0\"\npeers: []\n",
        serde_json::Value::from(sock.to_str().unwrap())
    );
    let config: Config = serde_yaml::from_str(&yaml).unwrap();
    let _ = std::fs::remove_file(sock);
    let (ready_tx, ready_rx) = std::sync::mpsc::channel();
    let (stop_tx, stop_rx) = tokio::sync::oneshot::channel::<()>();
    let thread = std::thread::spawn(move || {
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async move {
            let mut node = Node::with_identity(identity, config).unwrap();
            node.start().await.unwrap();
            ready_tx.send(node.npub()).unwrap();
            let _ = node.run_rx_loop_with_shutdown(async {
                let _ = stop_rx.await;
            })
            .await;
            let _ = node.stop().await;
        });
    });
    let node_npub = ready_rx.recv_timeout(Duration::from_secs(30)).unwrap();
    let mut tries = 0;
    let link = loop {
        match NativeLink::connect(sock, page) {
            Ok(l) => break l,
            Err(_) if tries < 50 => {
                tries += 1;
                std::thread::sleep(Duration::from_millis(100));
            }
            Err(e) => panic!("datagram API: {e}"),
        }
    };
    let link_npub = link.local_npub();
    drop(link);
    let _ = stop_tx.send(());
    thread.join().unwrap();
    (link_npub, node_npub)
}

#[test]
fn a_restart_keeps_the_vault_npub_the_page_sees() {
    let dir = std::env::temp_dir().join(format!("wrv-restart-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let sock = dir.join("api.sock");
    let nsec = encode_nsec(&Identity::generate().keypair().secret_key());
    let want = Identity::from_secret_key(decode_nsec(&nsec).unwrap()).npub();
    let page = Identity::generate().npub();
    let mut seen = Vec::new();
    for _ in 0..2 {
        let id = Identity::from_secret_key(decode_nsec(&nsec).unwrap());
        seen.push(link_npub(id, &sock, &page));
    }
    // `local_npub` is the flow's local address, `<npub>:<port>`. This test
    // builds its own node the way the vault does; it checks the native link
    // reports that node's key, not the app's start path.
    assert_eq!(seen[0], (format!("{want}:7447"), want), "the link speaks as the node's key");
    assert_eq!(seen[1], seen[0], "a restart keeps the npub the page sees");
    std::fs::remove_dir_all(&dir).unwrap();
}
