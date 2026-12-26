//! Own-devices mode, for a vault that serves only its owner's devices (the
//! Mac app, in place of the fipsv2-probe helper's `serve --peer`).
//!
//! With `own_devices` set at start:
//! - traversal offers are answered only from those npubs (fips's
//!   `policy: configured_only` answers configured via-Nostr peers only), so
//!   this node's public address goes to no one else;
//! - each one is dialed at start, as a configured peer;
//! - mesh packets from anyone else never reach their stack: they go to the
//!   strangers' stack ([`crate::strangers`]), which is capped, or are
//!   dropped when there is none;
//! - `ingress` dials own devices only, since a dial sends this node's address.
//! - own devices' sharing has no byte or connection caps: those are for
//!   strangers, in their own stack.
//!
//! A paired device that moved to FIPS Node reaches this engine with FIPS
//! Node's key, not its NV mesh key. The apps check the device's binding
//! (haven-go `mesh_node_binding.go`) and list the bound node npub here too,
//! beside the mesh npub, so a mixed pair (one side on FIPS Node, one still on
//! this engine) keeps working. The list stays the only input: this module
//! never sees a binding, only npubs the app already checked.

use std::collections::HashSet;
use std::net::Ipv6Addr;
use std::sync::mpsc::{Receiver, Sender};

use anyhow::Result;
use fips::fips_core::identity::PeerIdentity;

/// The owner's devices, as the mesh knows them.
pub struct OwnDevices {
    /// Canonical npubs (re-encoded from their keys).
    pub npubs: Vec<String>,
    /// Their mesh addresses, which FIPS writes into each packet's IPv6 source
    /// from the authenticated session.
    pub addresses: HashSet<Ipv6Addr>,
}

impl OwnDevices {
    /// `None` for an empty list: the node is open, as before. Each npub is
    /// decoded and re-encoded, so no input can reach the config as text. One
    /// that does not decode (a hand-edited config) is logged and skipped, so it
    /// cannot stop the engine; a list of only bad ones stays closed, not open.
    pub fn parse(npubs: &[String]) -> Result<Option<Self>> {
        if npubs.is_empty() {
            return Ok(None);
        }
        let mut out = Self { npubs: Vec::new(), addresses: HashSet::new() };
        for npub in npubs {
            let id = match PeerIdentity::from_npub(npub) {
                Ok(id) => id,
                Err(e) => {
                    tracing::warn!("skipping own device {npub:?}: {e:#}");
                    continue;
                }
            };
            let npub = id.npub();
            if !out.npubs.contains(&npub) {
                out.addresses.insert(id.address().to_ipv6());
                out.npubs.push(npub);
            }
        }
        Ok(Some(out))
    }

    /// As [`Self::parse`], but `read_anyone` keeps own-devices mode on with
    /// an empty list: a phone with no other device still answers no one.
    pub fn parse_for(npubs: &[String], read_anyone: bool) -> Result<Option<Self>> {
        match Self::parse(npubs)? {
            None if read_anyone => Ok(Some(Self { npubs: Vec::new(), addresses: HashSet::new() })),
            own => Ok(own),
        }
    }

    pub fn contains(&self, npub: &str) -> bool {
        PeerIdentity::from_npub(npub).is_ok_and(|id| self.npubs.contains(&id.npub()))
    }

    /// The `node.limits` block that keeps a session slot for each of these
    /// npubs however full strangers make the table (`reserved_npubs`; the
    /// fork's patch F makes this node initiate to a listed key whose setup
    /// was refused, so a forger claiming one gets nothing). Empty for no
    /// devices: unlike the allowlist, an empty list reserves nothing.
    pub fn reserved_yaml(&self) -> String {
        if self.npubs.is_empty() {
            return String::new();
        }
        let list: Vec<String> = self.npubs.iter().map(|n| format!("\"{n}\"")).collect();
        format!("  limits:\n    reserved_npubs: [{}]\n", list.join(", "))
    }
}

/// The sender of a mesh packet, from its IPv6 source.
fn source(pkt: &[u8]) -> Option<Ipv6Addr> {
    if pkt.len() < 40 || pkt[0] >> 4 != 6 {
        return None;
    }
    let src: [u8; 16] = pkt[8..24].try_into().ok()?;
    Some(Ipv6Addr::from(src))
}

/// IPv6 next header for ICMPv6.
const ICMPV6: u8 = 58;

/// Passes own devices' packets to their stack, and everyone else's to the
/// strangers' stack (dropped without one). FIPS's own ICMPv6 (no route to a
/// peer) carries `me` as its source and goes to both, so a splice to a gone
/// peer resets instead of hanging; anything else from `me` is dropped, so
/// that source is no way into the owner's stack. Returns when the mesh or
/// own stack closes.
pub fn filter(
    from_mesh: Receiver<Vec<u8>>,
    me: Ipv6Addr,
    own: HashSet<Ipv6Addr>,
    to_stack: Sender<Vec<u8>>,
    to_strangers: Option<Sender<Vec<u8>>>,
) {
    for pkt in from_mesh {
        let Some(src) = source(&pkt) else { continue };
        if src == me {
            if pkt[6] != ICMPV6 {
                continue;
            }
            if let Some(s) = &to_strangers {
                let _ = s.send(pkt.clone());
            }
        } else if !own.contains(&src) {
            if let Some(s) = &to_strangers {
                let _ = s.send(pkt);
            }
            continue;
        }
        if to_stack.send(pkt).is_err() {
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use fips::Identity;

    fn v6(src: Ipv6Addr) -> Vec<u8> {
        let mut p = vec![0u8; 60];
        p[0] = 0x60;
        p[6] = 6; // TCP
        p[8..24].copy_from_slice(&src.octets());
        p
    }

    fn icmp6(src: Ipv6Addr) -> Vec<u8> {
        let mut p = v6(src);
        p[6] = ICMPV6;
        p
    }

    #[test]
    fn only_own_devices_and_this_node_reach_the_stack() {
        let own_dev: Ipv6Addr = "fd00::1".parse().unwrap();
        let stranger: Ipv6Addr = "fd00::2".parse().unwrap();
        let me: Ipv6Addr = "fd00::3".parse().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let (stack_tx, stack_rx) = std::sync::mpsc::channel();
        for p in [v6(own_dev), v6(stranger), icmp6(me), vec![0x45; 60], vec![0x60; 10]] {
            tx.send(p).unwrap();
        }
        drop(tx);
        filter(rx, me, HashSet::from([own_dev]), stack_tx, None);
        let passed: Vec<_> = stack_rx.try_iter().collect();
        assert_eq!(passed, vec![v6(own_dev), icmp6(me)]);
    }

    #[test]
    fn strangers_go_to_their_own_stack_never_to_the_owners() {
        let own_dev: Ipv6Addr = "fd00::1".parse().unwrap();
        let stranger: Ipv6Addr = "fd00::2".parse().unwrap();
        let me: Ipv6Addr = "fd00::3".parse().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let (stack_tx, stack_rx) = std::sync::mpsc::channel();
        let (strangers_tx, strangers_rx) = std::sync::mpsc::channel();
        for p in [v6(own_dev), v6(stranger), icmp6(me), vec![0x45; 60]] {
            tx.send(p).unwrap();
        }
        drop(tx);
        filter(rx, me, HashSet::from([own_dev]), stack_tx, Some(strangers_tx));
        assert_eq!(stack_rx.try_iter().collect::<Vec<_>>(), vec![v6(own_dev), icmp6(me)]);
        assert_eq!(strangers_rx.try_iter().collect::<Vec<_>>(), vec![v6(stranger), icmp6(me)]);
    }

    #[test]
    fn only_icmpv6_from_this_node_passes() {
        // FIPS writes `me` only on its own ICMPv6; any other protocol with
        // that source reaches neither stack.
        let own_dev: Ipv6Addr = "fd00::1".parse().unwrap();
        let me: Ipv6Addr = "fd00::3".parse().unwrap();
        let mut udp = v6(me);
        udp[6] = 17;
        let (tx, rx) = std::sync::mpsc::channel();
        let (stack_tx, stack_rx) = std::sync::mpsc::channel();
        let (strangers_tx, strangers_rx) = std::sync::mpsc::channel();
        for p in [v6(me), udp, icmp6(me)] {
            tx.send(p).unwrap();
        }
        drop(tx);
        filter(rx, me, HashSet::from([own_dev]), stack_tx, Some(strangers_tx));
        assert_eq!(stack_rx.try_iter().collect::<Vec<_>>(), vec![icmp6(me)]);
        assert_eq!(strangers_rx.try_iter().collect::<Vec<_>>(), vec![icmp6(me)]);
    }

    #[test]
    fn a_list_is_parsed_canonical_and_once() {
        assert!(OwnDevices::parse(&[]).unwrap().is_none(), "no list keeps the node open");
        let id = Identity::generate();
        let npub = id.npub();
        let other = Identity::generate().npub();
        let own = OwnDevices::parse(&[npub.clone(), npub.clone(), other.clone()]).unwrap().unwrap();
        assert_eq!(own.npubs, vec![npub.clone(), other.clone()]);
        assert_eq!(own.addresses.len(), 2);
        assert!(own.addresses.contains(&id.address().to_ipv6()));
        assert!(own.contains(&npub));
        assert!(!own.contains(&Identity::generate().npub()));
        assert!(!own.contains("npub1nope"));
        // Something that is not an npub never reaches the config, and a list
        // of only those stays closed rather than open.
        let hostile = format!("{npub}\"]\n      policy: open #");
        let closed = OwnDevices::parse(&[hostile]).unwrap().expect("still own-devices mode");
        assert!(closed.npubs.is_empty() && closed.addresses.is_empty());
    }

    #[test]
    fn a_bound_fips_node_npub_is_an_own_device() {
        // Mixed pair: the phone's mesh key and the FIPS Node key it bound
        // are both listed; packets from either reach the owners' stack, a
        // stranger's go to the strangers' stack.
        let (phone_mesh, phone_node, stranger) = (Identity::generate(), Identity::generate(), Identity::generate());
        let own = OwnDevices::parse(&[phone_mesh.npub(), phone_node.npub()]).unwrap().unwrap();
        assert!(own.contains(&phone_node.npub()) && own.contains(&phone_mesh.npub()));
        let me: Ipv6Addr = "fd00::3".parse().unwrap();
        let (node_src, stranger_src) = (phone_node.address().to_ipv6(), stranger.address().to_ipv6());
        let (tx, rx) = std::sync::mpsc::channel();
        let (stack_tx, stack_rx) = std::sync::mpsc::channel();
        let (strangers_tx, strangers_rx) = std::sync::mpsc::channel();
        for p in [v6(node_src), v6(stranger_src)] {
            tx.send(p).unwrap();
        }
        drop(tx);
        filter(rx, me, own.addresses.clone(), stack_tx, Some(strangers_tx));
        assert_eq!(stack_rx.try_iter().collect::<Vec<_>>(), vec![v6(node_src)]);
        assert_eq!(strangers_rx.try_iter().collect::<Vec<_>>(), vec![v6(stranger_src)]);
        // Re-bound (FIPS Node reset): the app lists the new node only, so the
        // old node's packets are a stranger's.
        let new_node = Identity::generate();
        let rebound = OwnDevices::parse(&[phone_mesh.npub(), new_node.npub()]).unwrap().unwrap();
        assert!(!rebound.addresses.contains(&node_src));
        assert!(rebound.addresses.contains(&new_node.address().to_ipv6()));
    }

    #[test]
    fn a_bad_npub_is_skipped_and_the_good_one_kept() {
        let good = Identity::generate().npub();
        let own = OwnDevices::parse(&["npub1nope".into(), good.clone()]).unwrap().unwrap();
        assert_eq!(own.npubs, vec![good]);
        assert_eq!(own.addresses.len(), 1);
    }

    #[test]
    fn the_config_answers_and_dials_own_devices_only() {
        // Answered = configured peers using Nostr traversal (configured_only).
        let answered = |cfg: &fips::Config| -> Vec<String> {
            cfg.peers.iter().filter(|p| p.uses_nostr()).map(|p| p.npub.clone()).collect()
        };
        let (phone, page, friend) = (Identity::generate().npub(), Identity::generate().npub(), Identity::generate().npub());
        let opts = crate::StartOptions {
            own_devices: vec![phone.clone(), page.clone()],
            peers: vec![phone.clone()],
            ..Default::default()
        };
        let yaml = crate::config_yaml(&opts).unwrap();
        let cfg: fips::Config = serde_yaml::from_str(&yaml).expect("parses");
        let dialed: Vec<_> = cfg.peers.iter().map(|p| p.npub.clone()).collect();
        assert_eq!(dialed, vec![phone.clone(), page.clone()], "each own device dialed once");
        assert_eq!(answered(&cfg), vec![phone.clone(), page], "the page npub is a configured peer, so its offers are answered");
        assert!(!yaml.contains(&friend));
        assert!(cfg.node.leaf_only);

        // A bad npub, own device or peer, is skipped rather than failing the start.
        let opts = crate::StartOptions { own_devices: vec!["npub1nope".into(), phone.clone()], peers: vec!["npub1typo".into()], ..Default::default() };
        let yaml = crate::config_yaml(&opts).unwrap();
        assert!(!yaml.contains("npub1nope") && !yaml.contains("npub1typo"));
        let cfg: fips::Config = serde_yaml::from_str(&yaml).expect("parses");
        assert_eq!(answered(&cfg), vec![phone.clone()]);
        // Only bad ones: answering no one, never open.
        let opts = crate::StartOptions { own_devices: vec!["npub1nope".into()], ..Default::default() };
        let cfg: fips::Config = serde_yaml::from_str(&crate::config_yaml(&opts).unwrap()).expect("parses");
        assert!(answered(&cfg).is_empty());
        // Strangers are a part of own-devices mode: an open node has no door.
        let open_strangers = crate::StartOptions { strangers_port: 7778, ..Default::default() };
        assert!(crate::config_yaml(&open_strangers).is_err());
        let with = crate::StartOptions { own_devices: vec![phone.clone()], strangers_port: 7778, public_seeds: true, ..Default::default() };
        let cfg: fips::Config = serde_yaml::from_str(&crate::config_yaml(&with).unwrap()).expect("parses");
        assert_eq!(answered(&cfg), vec![phone], "offers stay own-devices-only");
    }
}
