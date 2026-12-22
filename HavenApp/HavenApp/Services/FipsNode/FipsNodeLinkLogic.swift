import Foundation
import CryptoKit

/// The pure parts of Nostr Vault's one checked link to FIPS Node (the Mac
/// for now): the v2 bridge `hello` the node key signs, and the node npub
/// pinned on first sight, as Meshign does (fips-apple
/// docs/BRIDGE_CONTRACT.md `hello`; Meshign Clave/Fips/FipsSignerNode.swift).
/// A bridge reply counts only when the node key signed this hello's fresh
/// challenge; an unsigned `status` never names the node. Unit-tested in
/// MediaLogicTests.
enum FipsNodeLinkLogic {
    /// The name FIPS Node lists Nostr Vault under (its Apps list, "Active now").
    static let appName = "Nostr Vault"
    /// While NV is open it says hello this often; FIPS Node shows an app
    /// seen in the last 2 minutes as "Active now".
    static let interval: TimeInterval = 30

    static let tag = Data("fipsnode-bridge/1/node".utf8)
    static let pinKey = "fipsNode.link.pinnedNode"

    /// What one hello proved.
    enum Hello: Equatable {
        /// The node proved this key, and it is the pinned one (or none is pinned).
        case node(String)
        /// A good signature by a key that isn't the pinned node.
        case notYours(String)
        /// The tunnel is up but the node is not running.
        case stopped
        /// The node doesn't speak api level 1.
        case tooOld
    }

    /// The request: `app` is a throwaway id (random 32 bytes as an npub;
    /// the node never asks it to prove anything), `nc` this hello's challenge.
    static func request(app: Data, nc: Data, name: String = appName) -> Data? {
        guard app.count == 32, nc.count == 16, let npub = Bech32.encode(hrp: "npub", data: app) else { return nil }
        let body: [String: Any] = ["v": 2, "op": "hello", "api": 1, "app": npub, "nc": hex(nc), "name": name]
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// What the node key signs: SHA-256(tag ‖ nc ‖ ns ‖ app).
    static func digest(nc: Data, ns: Data, app: Data) -> Data {
        Data(SHA256.hash(data: tag + nc + ns + app))
    }

    /// What a reply proves for challenge `nc` from `app`. Nil for a reply
    /// that proves nothing (bad signature, malformed): the same as no FIPS
    /// Node. `verify` is BIP-340 (x-only key, digest, signature).
    static func check(_ reply: Data, nc: Data, app: Data, pinned: String?,
                      verify: (Data, Data, Data) -> Bool) -> Hello? {
        guard let o = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              (o["v"] as? NSNumber)?.intValue == 2, o["op"] as? String == "hello" else { return nil }
        switch o["error"] as? String {
        case "node_stopped": return .stopped
        case "api_level": return .tooOld
        case .some: return nil
        case .none: break
        }
        guard o["ok"] as? String == "hello", let node = o["node"] as? String,
              Bech32.hasValidChecksum(node), let dec = Bech32.decode(node), dec.hrp == "npub", dec.data.count == 32,
              let ns = unhex(o["ns"] as? String, bytes: 16), let sig = unhex(o["sig"] as? String, bytes: 64),
              nc.count == 16, app.count == 32,
              verify(dec.data, digest(nc: nc, ns: ns, app: app), sig) else { return nil }
        if let pinned, pinned != node { return .notYours(node) }
        return .node(node)
    }

    // MARK: - The link's state

    enum State: Equatable {
        /// Not asked yet.
        case unknown
        /// The pinned node proved its key and its tunnel holds its own address.
        case connected(npub: String, address: String)
        /// No checked reply: FIPS Node is off or not installed.
        case off
        /// The node is not running inside its tunnel.
        case stopped
        /// Another key answered on the bridge.
        case notYours(String)
        case tooOld
        /// The node proved its key, but no tunnel holds its address yet.
        case noTunnel
    }

    /// The state for one hello and this Mac's interface addresses. Connected
    /// only when a utun holds the address the node's own key derives, so a
    /// page sent to the mesh really takes that node's tunnel.
    static func state(_ hello: Hello?, interfaces: [(name: String, address: String)]) -> State {
        switch hello {
        case .none: return .off
        case .stopped: return .stopped
        case .tooOld: return .tooOld
        case .notYours(let npub): return .notYours(npub)
        case .node(let npub):
            guard let own = FipsNodeRouteLogic.fipsAddress(npub: npub) else { return .off }
            let held = interfaces.contains { $0.name.hasPrefix("utun") && sameAddress($0.address, own) }
            return held ? .connected(npub: npub, address: own) : .noTunnel
        }
    }

    /// The line the app shows.
    static func label(_ s: State) -> String {
        switch s {
        case .unknown: return "Checking FIPS Node…"
        case .connected: return "Connected to FIPS Node"
        case .off: return "FIPS Node isn't running"
        case .stopped: return "FIPS Node is off. Turn it on in FIPS Node."
        case .notYours: return "This isn't your FIPS Node"
        case .tooOld: return "Update FIPS Node"
        case .noTunnel: return "FIPS Node is starting…"
        }
    }

    static func sameAddress(_ a: String, _ b: String) -> Bool {
        func bytes(_ t: String) -> [UInt8]? {
            let bare = t.split(separator: "%", maxSplits: 1).first.map(String.init) ?? t
            var x = in6_addr()
            guard inet_pton(AF_INET6, bare, &x) == 1 else { return nil }
            return withUnsafeBytes(of: x) { Array($0) }
        }
        guard let x = bytes(a), let y = bytes(b) else { return false }
        return x == y
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func unhex(_ s: String?, bytes: Int) -> Data? {
        guard let s, s.utf8.count == bytes * 2 else { return nil }
        var out = Data(capacity: bytes)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard s[i..<j].allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
                  let b = UInt8(s[i..<j], radix: 16) else { return nil }
            out.append(b)
            i = j
        }
        return out
    }
}
