import Foundation
import CryptoKit

/// FIPS Node bridge v2 (api 1), the app side: the wire, the digests, the
/// session keys, the MAC framing and the strict parser.
///
/// Contract: fips-apple `docs/BRIDGE_CONTRACT.md` "Bridge v2" and
/// `docs/PAIRING.md`. Vectors: MediaLogicTests `Fixtures/FipsBridge/
/// BridgeV2Vectors.json` (copied from fips-apple). Pure Foundation +
/// CryptoKit; the curve operations (BIP-340, ECDH) come from libhaven
/// (`haven-go/fips_bridge_keys.go`) as closures, see `FipsBridgeV2Client.AppKeys`.
enum FipsBridgeV2 {
    static let api = 1
    /// The bridge: UDP 127.0.0.1:4240.
    static let port: UInt16 = 4240

    static let tagNode = Data("fipsnode-bridge/1/node".utf8)
    static let tagApp = Data("fipsnode-bridge/1/app".utf8)
    static let tagPair = Data("fipsnode-pair/1".utf8)
    static let infoApp = Data("fipsnode-bridge/1/mac/app".utf8)
    static let infoNode = Data("fipsnode-bridge/1/mac/node".utf8)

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

    /// The 32-byte key of a lowercase npub with a valid checksum, or nil.
    /// The bridge always writes keys lowercase; anything else is refused.
    static func key(npub: String) -> Data? {
        guard npub.count == 63, npub.hasPrefix("npub1"), npub.lowercased() == npub,
              Bech32.hasValidChecksum(npub), let r = Bech32.decode(npub),
              r.hrp == "npub", r.data.count == 32 else { return nil }
        return r.data
    }

    static func npub(key: Data) -> String? { key.count == 32 ? Bech32.encode(hrp: "npub", data: key) : nil }

    static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        parts.forEach { h.update(data: $0) }
        return Data(h.finalize())
    }

    static func randomBytes(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }

    // MARK: digests (docs/PAIRING.md "Encoding rules")

    /// What the node key signs in `hello`.
    static func helloDigest(nc: Data, ns: Data, app: Data) -> Data { sha256(tagNode, nc, ns, app) }
    /// What the app key signs in `auth` (libhaven builds the same from `ns ‖ nc ‖ node`).
    static func authDigest(ns: Data, nc: Data, node: Data) -> Data { sha256(tagApp, ns, nc, node) }
    /// What the node key signs in the pair return link B.
    static func pairDigest(app: Data, n: Data, node: Data) -> Data { sha256(tagPair, app, n, node) }

    /// `k_app`, `k_node` from the ECDH x-coordinate.
    static func sessionKeys(shared: Data, nc: Data, ns: Data) -> (app: SymmetricKey, node: SymmetricKey) {
        let ikm = SymmetricKey(data: shared)
        let salt = nc + ns
        return (HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: infoApp, outputByteCount: 32),
                HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: infoNode, outputByteCount: 32))
    }

    // MARK: MAC framing (docs/BRIDGE_CONTRACT.md "Session datagrams")

    private static let macMarker = Array(#","mac":""#.utf8)

    /// `body` (JSON ending in `}`) with `,"mac":"<hex>"}` in place of its last `}`.
    static func seal(_ body: Data, key: SymmetricKey) -> Data {
        let mac = Data(HMAC<SHA256>.authenticationCode(for: body, using: key))
        return body.dropLast() + Data(#","mac":""#.utf8) + Data(hex(mac).utf8) + Data(#""}"#.utf8)
    }

    /// The body `B` and its MAC, or nil when the tail isn't exactly `,"mac":"<64 hex>"}`.
    static func unseal(_ wire: Data) -> (body: Data, mac: Data)? {
        let w = Array(wire)
        let tail = macMarker.count + 64 + 2
        guard w.count > tail, Array(w[(w.count - tail)..<(w.count - tail + macMarker.count)]) == macMarker,
              w[w.count - 2] == UInt8(ascii: "\""), w[w.count - 1] == UInt8(ascii: "}"),
              let mac = unhex(String(decoding: w[(w.count - 66)..<(w.count - 2)], as: UTF8.self), bytes: 32)
        else { return nil }
        return (Data(w[..<(w.count - tail)]) + Data("}".utf8), mac)
    }

    static func macOK(_ body: Data, _ mac: Data, key: SymmetricKey) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: body, using: key)
    }

    private static let sidMarker = Array(#""sid":""#.utf8)

    /// `"sid":"` exactly once, then 16 lowercase hex and `"`; nil otherwise.
    static func scanSid(_ body: Data) -> String? {
        let b = Array(body)
        var at: Int?
        var i = 0
        while i + sidMarker.count <= b.count {
            if b[i] == sidMarker[0], Array(b[i..<(i + sidMarker.count)]) == sidMarker {
                guard at == nil else { return nil }
                at = i
                i += sidMarker.count
            } else {
                i += 1
            }
        }
        guard let at else { return nil }
        let start = at + sidMarker.count
        guard start + 17 <= b.count, b[start + 16] == UInt8(ascii: "\"") else { return nil }
        let sid = String(decoding: b[start..<(start + 16)], as: UTF8.self)
        return unhex(sid, bytes: 8) == nil ? nil : sid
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
