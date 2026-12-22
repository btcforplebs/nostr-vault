import Foundation
import Security

/// Nostr Vault's side of the FIPS Node bridge, plain v1 (fips-apple
/// `docs/BRIDGE_CONTRACT.md`): UDP 127.0.0.1:4240, one JSON request, one
/// reply. Like upstream, any local app just asks; there is no pairing, no app
/// key and no session. The only op used here is `stream`, which reaches the
/// signer's `npub:port` over the mesh (the node's own npub hairpins to the
/// door on this phone).
///
/// Pure: the datagram exchange (`ask`) is injected, so the §1.5 states can be
/// driven by a fake bridge in MediaLogicTests. The app wires `ask` to the
/// real socket (`FipsNodeBridgeClient`). Blocking: call it off the main thread.
enum FipsNodeBridge {
    /// The bridge: UDP 127.0.0.1:4240.
    static let port: UInt16 = 4240
    /// The `app` name FIPS Node lists under "Apps using this node".
    static let appName = "Nostr Vault"

    enum Failure: Error, Equatable {
        /// Nothing answered on :4240 in time: FIPS Node is off or not installed.
        case noReply
        /// An answer that isn't a well-formed `stream` reply.
        case badReply
        /// A named refusal (`not_connected`, `refused`, `no_service`,
        /// `unsupported`, `invalid_name`, `invalid_input`, …).
        case refused(String)
    }

    /// The reply to `stream`: connect to `127.0.0.1:local` within 10 s, send
    /// `token\n`, expect `proof\n`.
    struct StreamGrant: Equatable {
        let local: UInt16
        let token: String
        let proof: String
    }

    /// `{"app":"Nostr Vault","npub":…,"op":"stream","port":…,"v":1}`.
    static func streamRequest(npub: String, port: UInt16) -> Data {
        body(["v": 1, "op": "stream", "npub": npub, "port": Int(port), "app": appName])
    }

    /// The grant in a `stream` reply. A named `error` throws `refused`.
    static func streamGrant(_ reply: Data) throws -> StreamGrant {
        guard let r = strictObject(reply), r["v"].flatMap(int) == 1, r["op"] as? String == "stream"
        else { throw Failure.badReply }
        if let e = r["error"] as? String { throw Failure.refused(e) }
        guard r["ok"] as? String == "stream", let local = int(r["local"]), (1...65535).contains(local),
              let token = r["token"] as? String, unhex(token, bytes: 16) != nil,
              let proof = r["proof"] as? String, unhex(proof, bytes: 16) != nil
        else { throw Failure.badReply }
        return StreamGrant(local: UInt16(local), token: token, proof: proof)
    }

    /// `stream` to `npub:port`: one request, one reply.
    static func stream(npub: String, port: UInt16, ask: (Data) throws -> Data) throws -> StreamGrant {
        try streamGrant(ask(streamRequest(npub: npub, port: port)))
    }

    /// `resolve`: whether FIPS Node is running, and that it derives the same
    /// fd address for `npub` as this app does. Nil when not.
    static func resolve(npub: String, ask: (Data) throws -> Data) -> String? {
        guard let own = FipsNodeRouteLogic.fipsAddress(npub: npub),
              let reply = try? ask(body(["v": 1, "op": "resolve", "npub": npub, "app": appName])),
              let r = strictObject(reply), r["v"].flatMap(int) == 1, r["op"] as? String == "resolve",
              r["ok"] as? String == "resolved", r["addr"] as? String == own else { return nil }
        return own
    }

    /// `status`: this device's own mesh address, the tunnel's, while the node
    /// runs. Nil when it doesn't, or when the address isn't its npub's.
    static func ownAddress(ask: (Data) throws -> Data) -> String? {
        guard let reply = try? ask(body(["v": 1, "op": "status", "app": appName])),
              let r = strictObject(reply), r["v"].flatMap(int) == 1, r["op"] as? String == "status",
              r["ok"] as? String == "status", r["running"] as? Bool == true,
              let npub = r["npub"] as? String, let own = FipsNodeRouteLogic.fipsAddress(npub: npub),
              r["address"] as? String == own else { return nil }
        return own
    }

    // MARK: encodings

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    /// Lowercase hex of exactly `bytes` bytes, or nil (uppercase is refused).
    static func unhex(_ s: String, bytes: Int) -> Data? {
        let u = Array(s.utf8)
        guard u.count == bytes * 2 else { return nil }
        var out = Data(capacity: bytes)
        var i = 0
        while i < u.count {
            guard let hi = nibble(u[i]), let lo = nibble(u[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    static func randomBytes(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }

    /// One JSON object with no duplicate key at any depth, or nil
    /// (Foundation silently keeps one of two duplicates).
    static func strictObject(_ d: Data) -> [String: Any]? {
        var s = FipsStrictJSON(Array(d))
        guard s.value(depth: 0), s.atEnd() else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// JSON for a request body: sorted keys, no slash escaping.
    static func body(_ o: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    /// An integer field that is a JSON number, not a bool.
    static func int(_ v: Any?) -> Int? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: n.doubleValue)
    }
}

/// A structure-only JSON scan that refuses duplicate object keys (keys
/// compared after unescaping, so `"\u0073id"` is `"sid"`).
struct FipsStrictJSON {
    let b: [UInt8]
    var i = 0
    init(_ b: [UInt8]) { self.b = b }

    mutating func ws() { while i < b.count, [0x20, 0x09, 0x0a, 0x0d].contains(b[i]) { i += 1 } }
    mutating func atEnd() -> Bool { ws(); return i == b.count }

    mutating func value(depth: Int) -> Bool {
        guard depth < 16 else { return false }
        ws()
        guard i < b.count else { return false }
        switch b[i] {
        case UInt8(ascii: "{"): return object(depth: depth)
        case UInt8(ascii: "["): return array(depth: depth)
        case UInt8(ascii: "\""): return string() != nil
        case UInt8(ascii: "t"): return literal("true")
        case UInt8(ascii: "f"): return literal("false")
        case UInt8(ascii: "n"): return literal("null")
        default: return number()
        }
    }

    mutating func object(depth: Int) -> Bool {
        i += 1
        var keys = Set<String>()
        ws()
        if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return true }
        while true {
            ws()
            guard i < b.count, b[i] == UInt8(ascii: "\""), let k = string(), keys.insert(k).inserted else { return false }
            ws()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return false }
            i += 1
            guard value(depth: depth + 1) else { return false }
            ws()
            guard i < b.count else { return false }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            if b[i] == UInt8(ascii: "}") { i += 1; return true }
            return false
        }
    }

    mutating func array(depth: Int) -> Bool {
        i += 1
        ws()
        if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return true }
        while true {
            guard value(depth: depth + 1) else { return false }
            ws()
            guard i < b.count else { return false }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            if b[i] == UInt8(ascii: "]") { i += 1; return true }
            return false
        }
    }

    /// The unescaped string at `i` (a quote), or nil.
    mutating func string() -> String? {
        i += 1
        var scalars = String.UnicodeScalarView()
        var raw: [UInt8] = []
        func flush() { scalars.append(contentsOf: String(decoding: raw, as: UTF8.self).unicodeScalars); raw = [] }
        while i < b.count {
            let c = b[i]
            if c == UInt8(ascii: "\"") { i += 1; flush(); return String(scalars) }
            if c < 0x20 { return nil }
            if c == UInt8(ascii: "\\") {
                flush()
                i += 1
                guard i < b.count else { return nil }
                let simple: [UInt8: Unicode.Scalar] = [UInt8(ascii: "\""): "\"", UInt8(ascii: "\\"): "\\",
                                                       UInt8(ascii: "/"): "/", UInt8(ascii: "b"): "\u{8}",
                                                       UInt8(ascii: "f"): "\u{c}", UInt8(ascii: "n"): "\n",
                                                       UInt8(ascii: "r"): "\r", UInt8(ascii: "t"): "\t"]
                if let s = simple[b[i]] { scalars.append(s); i += 1; continue }
                guard b[i] == UInt8(ascii: "u"), let u = hex4() else { return nil }
                if (0xD800...0xDBFF).contains(u) {
                    guard i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") else { return nil }
                    i += 1
                    guard let lo = hex4(), (0xDC00...0xDFFF).contains(lo),
                          let s = Unicode.Scalar(0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)) else { return nil }
                    scalars.append(s)
                } else {
                    guard let s = Unicode.Scalar(u) else { return nil }
                    scalars.append(s)
                }
                continue
            }
            raw.append(c)
            i += 1
        }
        return nil
    }

    /// After `\u` (i at the `u`): four hex digits.
    mutating func hex4() -> UInt32? {
        i += 1
        guard i + 4 <= b.count, let v = UInt32(String(decoding: b[i..<(i + 4)], as: UTF8.self), radix: 16) else { return nil }
        i += 4
        return v
    }

    mutating func literal(_ w: String) -> Bool {
        let u = Array(w.utf8)
        guard i + u.count <= b.count, Array(b[i..<(i + u.count)]) == u else { return false }
        i += u.count
        return true
    }

    mutating func number() -> Bool {
        let start = i
        while i < b.count, "+-0123456789.eE".utf8.contains(b[i]) { i += 1 }
        return i > start
    }
}
