import Foundation

/// What a nearby device (AWDL, or a shared Wi-Fi) says about itself, and the
/// rules for who opens the link. Pure: no radio here (NearbyRadio carries it).
///
/// The advert is the standard FIPS one: Bonjour `_fips._udp`, TXT `npub` (the
/// MESH key, never the account key) and `v`. Nothing else: no device name,
/// IP or port. The service name is random per run.
enum NearbyAdvert {
    static let serviceType = "_fips._udp"
    static let domain = "local."
    static let version = "1"

    /// At most this many flows we open, and separately this many the other
    /// side opens, so strangers filling one cap never block the other.
    static let maxOutbound = 8
    static let maxInbound = 8
    /// At most this many inbound flows from one sender address (one device
    /// opening many source ports).
    static let maxInboundPerHost = 2
    /// A flow the engine has sent nothing on for this long is dropped. Only
    /// engine traffic counts: datagrams from the radio never keep a flow alive.
    static let idleTimeout: TimeInterval = 30
    /// An inbound flow the engine has not answered at all by now is junk
    /// (no valid handshake), and is dropped.
    static let unansweredTimeout: TimeInterval = 5
    /// An outbound flow whose peer has not linked by now is dropped, and that
    /// npub waits `failedBackoff` before it gets a slot again, trying its next
    /// advertised endpoint. A fake advert (an npub nobody holds the key to, or
    /// a copy of a real device's npub) never links, so it cannot hold a slot.
    static let linkTimeout: TimeInterval = 20
    static let failedBackoff: TimeInterval = 120
    /// The engine does not redial a nearby peer itself (manual policy), so
    /// the dialing side hands it the address again this often while the peer
    /// is still in the browse results.
    static let redialEvery: TimeInterval = 60

    /// The only TXT keys sent.
    static func txt(meshNpub: String) -> [String: String] {
        ["npub": meshNpub, "v": version]
    }

    /// The peer's mesh npub from its TXT, or nil when the record is not a
    /// FIPS one we can use (no npub, a malformed one, or our own).
    /// Only Nostr Vault adverts count: `v` must be ours, and a `scope` key
    /// marks Myco / upstream FIPS LAN discovery (`scope=fips-overlay-v1`),
    /// which share `_fips._udp` and are skipped (Android does the same).
    static func peerNpub(txt: [String: String], ownNpub: String) -> String? {
        guard txt["v"] == version, txt["scope"] == nil,
              let npub = txt["npub"]?.trimmingCharacters(in: .whitespaces),
              isNpub(npub), npub != ownNpub else { return nil }
        return npub
    }

    /// Seen over Apple peer-to-peer Wi-Fi (`awdl0`). Nearby is AWDL only for
    /// now: a FIPS node advertising on this Mac's loopback or the home
    /// network (upstream LAN discovery does) is not a nearby device.
    static func isPeerToPeer(interfaceNames: [String]) -> Bool {
        interfaceNames.contains { $0.hasPrefix("awdl") }
    }

    /// Shape check only (bech32 `npub1` + 58 chars); the engine checks the key.
    static func isNpub(_ s: String) -> Bool {
        guard s.count == 63, s.hasPrefix("npub1") else { return false }
        let charset = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
        return s.dropFirst(5).allSatisfy { charset.contains($0) }
    }

    /// Whether an inbound flow's sender address may be AWDL, from the address
    /// alone. AWDL is IPv6 link-local only, so IPv4 is refused; a named
    /// interface must be AWDL; an unnamed one must at least be link-local
    /// (the path is checked again on ready).
    static func inboundAddressMayBeAWDL(isIPv6: Bool, isLinkLocal: Bool, interfaceName: String?) -> Bool {
        guard isIPv6 else { return false }
        if let name = interfaceName { return isPeerToPeer(interfaceNames: [name]) }
        return isLinkLocal
    }

    /// The ready-time check for an inbound flow: every interface its path can
    /// use is AWDL (not merely one of them).
    static func pathIsAWDLOnly(interfaceNames: [String]) -> Bool {
        !interfaceNames.isEmpty && interfaceNames.allSatisfy { isPeerToPeer(interfaceNames: [$0]) }
    }

    /// Only the side with the smaller npub opens the flow and hands the engine
    /// the address, so two devices never build two flows to each other.
    static func shouldDial(own: String, peer: String) -> Bool { own < peer }

    /// A random service name per run: `nv-` and 8 hex digits.
    static func randomServiceName() -> String {
        "nv-" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    }
}
