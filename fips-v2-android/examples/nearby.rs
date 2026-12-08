//! Two-process check of the nearby (AWDL) path the app uses, on loopback with
//! no seeds and no tree: the shim's part is played by handing the engine the
//! other node's loopback address directly.
//!   nearby serve <door-port>          own-devices node sharing a door that answers "hello-nearby"
//!   nearby read <npub> <udp-port>     read_anyone node: ingress fails with no tree (-10),
//!                                     then NvFipsConnect + ingress fetches the door
use std::io::{Read, Write};
use std::time::{Duration, Instant};

fn offline(own: bool, read_anyone: bool, door: u16) -> nvfips::StartOptions {
    nvfips::StartOptions {
        relays: vec!["ws://127.0.0.1:9".into()],
        own_devices: if own { vec![nvfips_npub()] } else { Vec::new() },
        strangers_port: door,
        read_anyone,
        ..Default::default()
    }
}

/// Some other device's npub: own-devices mode with nobody else in it.
fn nvfips_npub() -> String {
    let nsec = nvfips::generate_nsec();
    nvfips::start(&nsec, &nvfips::StartOptions::default()).ok();
    let s: serde_json::Value = serde_json::from_str(&nvfips::status_json()).unwrap();
    nvfips::stop();
    s["npub"].as_str().unwrap().to_string()
}

fn main() {
    nvfips::init_logging();
    let args: Vec<String> = std::env::args().collect();
    let nsec = nvfips::generate_nsec();
    match args[1].as_str() {
        "serve" => {
            let door: u16 = args[2].parse().unwrap();
            let l = std::net::TcpListener::bind(("127.0.0.1", door)).unwrap();
            std::thread::spawn(move || {
                for mut s in l.incoming().flatten() {
                    let mut b = [0u8; 2048];
                    let _ = s.read(&mut b);
                    let _ = s.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 13\r\nConnection: close\r\n\r\nhello-nearby\n");
                }
            });
            nvfips::start(&nsec, &offline(true, false, door)).expect("start");
            assert_eq!(nvfips::export(1), 0);
            let s: serde_json::Value = serde_json::from_str(&nvfips::status_json()).unwrap();
            println!("SERVE {} {}", s["npub"].as_str().unwrap(), nvfips::nearby::udp_port().unwrap());
            loop {
                std::thread::sleep(Duration::from_secs(10));
            }
        }
        "read" => {
            let (npub, port) = (&args[2], &args[3]);
            nvfips::start(&nsec, &offline(true, true, 0)).expect("start");
            println!("before connect: ingress = {:?}", nvfips::ingress(npub).map(|_| "url"));
            assert_eq!(nvfips::nearby::connect(npub, &format!("127.0.0.1:{port}")), 0);
            let end = Instant::now() + Duration::from_secs(20);
            let url = loop {
                match nvfips::ingress(npub) {
                    Ok(u) => break u,
                    Err(c) if Instant::now() < end => {
                        println!("ingress {c}, retrying");
                        std::thread::sleep(Duration::from_millis(500));
                    }
                    Err(c) => panic!("ingress after connect: {c}"),
                }
            };
            let rest = url.strip_prefix("http://").unwrap();
            let (host, path) = rest.split_once('/').unwrap();
            let mut s = std::net::TcpStream::connect(host).unwrap();
            s.set_read_timeout(Some(Duration::from_secs(15))).unwrap();
            write!(s, "GET /{path}/ HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n").unwrap();
            let mut body = String::new();
            let _ = s.read_to_string(&mut body);
            println!("READ {}", body.lines().last().unwrap_or(""));
            println!("{}", nvfips::status_json());
        }
        _ => panic!("serve|read"),
    }
}
