import Foundation

/// What the FIPS Node app looks like from Nostr Vault on this device.
/// Detection only (plan P1, RESEARCH/NV_NEXT_VERSION_WITH_FIPS_NODE §5): no
/// traffic follows it yet. Android twin: none yet; `org.fips.client` waits for
/// upstream to call its API stable (P5).
enum FipsNodeState: Equatable {
    /// No answer from FIPS Node. On iOS this also covers "installed, tunnel
    /// off": the app has no URL scheme to look for, so iOS can't tell them apart.
    case absent
    /// Installed, but the node isn't running: the bridge says
    /// `running: false` (tunnel up, node starting), or on the Mac the app is
    /// there with no tunnel up.
    case installedIdle
    /// The node is up. `npub` is the node's mesh key (never an account key);
    /// the Mac's utun fallback has only the address, so `npub` is nil there.
    case running(npub: String?, address: String)
}

/// The pure parts of `FipsNodeProbe`, unit-tested in MediaLogicTests.
enum FipsNodeProbeLogic {
    /// FIPS Node's bridge: UDP on loopback (fips-apple docs/BRIDGE_CONTRACT.md).
    static let bridgePort: UInt16 = 4240
    /// Carries `app`, so FIPS Node's "Apps using this node" names us instead
    /// of "Unnamed app" (contract: "Naming your app"). It changes no reply.
    static let appName = "Nostr Vault"
    static let statusRequest = #"{"v":1,"op":"status","app":"Nostr Vault"}"#
    /// Bundle id of the Mac FIPS Node app (fips-apple app-mac/project.yml).
    static let macBundleID = "com.havenapp.fipsnode.mac"

    /// Reads a bridge `status` reply. Nil for anything that isn't one, so the
    /// caller treats it as no answer.
    static func state(fromStatusReply data: Data) -> FipsNodeState? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              o["v"] as? Int == 1, o["op"] as? String == "status", o["error"] == nil,
              let running = o["running"] as? Bool else { return nil }
        guard running else { return .installedIdle }
        guard let address = o["address"] as? String, isFipsAddress(address) else { return nil }
        let npub = (o["npub"] as? String).flatMap { $0.hasPrefix("npub1") ? $0 : nil }
        return .running(npub: npub, address: address)
    }

    /// A FIPS mesh address: IPv6 in fd00::/8, but not Tailscale's
    /// fd7a:115c:a1e0::/48, which also sits on a utun with a /128.
    static func isFipsAddress(_ text: String) -> Bool {
        let bare = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var a = in6_addr()
        guard inet_pton(AF_INET6, bare, &a) == 1 else { return false }
        let b = withUnsafeBytes(of: a) { Array($0) }
        guard b[0] == 0xfd else { return false }
        let tailscale: [UInt8] = [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0]
        return Array(b[0..<6]) != tailscale
    }

    /// The Mac fallback until FIPS Node's Mac tunnel opens the bridge: its
    /// tunnel is a utun whose own address is the node's fd /128
    /// (fips-apple app/Shared/TunnelNetworkSettings.swift). `interfaces` is
    /// (name, IPv6 address) for each address on this Mac.
    static func utunAddress(_ interfaces: [(name: String, address: String)]) -> String? {
        interfaces.first { $0.name.hasPrefix("utun") && isFipsAddress($0.address) }
            .map { $0.address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? $0.address }
    }

    /// A bridge answer, believed only as far as this device's interfaces
    /// back it: `running` needs its address on a utun here (Tron, #3501),
    /// else it counts as no answer. `interfaces` as in `utunAddress`.
    static func checked(_ state: FipsNodeState, interfaces: [(name: String, address: String)]) -> FipsNodeState {
        guard case let .running(_, address) = state else { return state }
        guard let want = in6Bytes(address) else { return .absent }
        let onTunnel = interfaces.contains { $0.name.hasPrefix("utun") && in6Bytes($0.address) == want }
        return onTunnel ? state : .absent
    }

    /// An IPv6 address's 16 bytes, any spelling, zone dropped.
    static func in6Bytes(_ text: String) -> [UInt8]? {
        let bare = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var a = in6_addr()
        guard inet_pton(AF_INET6, bare, &a) == 1 else { return nil }
        return withUnsafeBytes(of: a) { Array($0) }
    }

    /// The Mac's answer without a bridge reply. A fd utun only counts while
    /// the FIPS Node app is installed, so another VPN's fd tunnel isn't taken
    /// for it.
    static func macFallback(installed: Bool, utunAddress: String?) -> FipsNodeState {
        guard installed else { return .absent }
        if let address = utunAddress { return .running(npub: nil, address: address) }
        return .installedIdle
    }

    /// The one line in FIPS settings. Nil when FIPS Node is absent: no
    /// install nudge before the release that ships it (Logen).
    static func statusLine(_ state: FipsNodeState) -> String? {
        switch state {
        case .absent: return nil
        case .installedIdle: return "FIPS Node is installed but not running"
        case let .running(npub, address):
            return "Using FIPS Node · " + (npub.map(shortNpub) ?? address)
        }
    }

    static func shortNpub(_ npub: String) -> String {
        guard npub.count > 18 else { return npub }
        return "\(npub.prefix(10))…\(npub.suffix(6))"
    }
}

/// Switches only after two matching answers about 5 s apart, so a tunnel
/// coming up, a restart or a network change doesn't flip the app back and
/// forth on one answer.
struct FipsNodeSwitchGate: Equatable {
    /// Closest the confirming answer may be to the first (about 5 s apart).
    static let minGap: TimeInterval = 4.5
    /// Past this the first answer is too old to confirm anything.
    static let maxGap: TimeInterval = 30

    private(set) var current: FipsNodeState = .absent
    private(set) var candidate: FipsNodeState?
    private(set) var candidateAt: Date?

    /// Feeds one answer. Returns true when `current` changed.
    mutating func offer(_ state: FipsNodeState, at now: Date) -> Bool {
        if state == current {
            candidate = nil
            candidateAt = nil
            return false
        }
        if state == candidate, let first = candidateAt {
            let gap = now.timeIntervalSince(first)
            if gap < Self.minGap { return false }
            if gap <= Self.maxGap {
                current = state
                candidate = nil
                candidateAt = nil
                return true
            }
        }
        candidate = state
        candidateAt = now
        return false
    }
}
