import CryptoKit
import Foundation
@testable import MediaLogic

/// Made-up people for the live tests, with keys to sign as: an event with a
/// bad signature enters no list. The curve math is the app's, which
/// `SchnorrVerifierTests` checks against BIP-340's own vectors.
struct LiveTestPerson {
    private typealias U256 = SchnorrVerifier.U256
    private let secret: SchnorrVerifier.U256
    private let keyBytes: [UInt8]
    let pubkey: String

    init(_ seed: UInt64) {
        let point = Self.times(U256(seed))
        secret = point.y.isOdd ? SchnorrVerifier.order.minus(U256(seed)).value : U256(seed)
        keyBytes = Self.bytes(point.x)
        pubkey = Self.hex(keyBytes)
    }

    /// The JSON object a relay would send for a stream this person signs.
    func stream(d: String = "show", at createdAt: Int64, status: String = "live", content: String = "",
                _ extra: [[String]] = []) -> [String: Any] {
        let tags = [["d", d], ["status", status], ["streaming", "https://cdn.example/live.m3u8"]] + extra
        // `withoutEscapingSlashes` is NIP-01's form for the plain text used here.
        let fields: [Any] = [0, pubkey, createdAt, 30311, tags, content]
        let json = try! JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
        let hash = Array(SHA256.hash(data: json))
        let raw: [String: Any] = ["id": Self.hex(hash), "pubkey": pubkey, "created_at": createdAt, "kind": 30311,
                                  "tags": tags, "content": content, "sig": sign(hash)]
        // Through JSON, as the app reads it.
        let sent = try! JSONSerialization.data(withJSONObject: raw)
        return try! JSONSerialization.jsonObject(with: sent) as! [String: Any]
    }

    /// Their NIP-53 proof for the stream `signer` publishes as `d`.
    func proof(for signer: LiveTestPerson, d: String = "show") -> String {
        sign(Array(SHA256.hash(data: Data("30311:\(signer.pubkey):\(d)".utf8))))
    }

    private func sign(_ message: [UInt8]) -> String {
        var nonce = U256(Array(SHA256.hash(data: Self.bytes(secret) + message))[...])
        let point = Self.times(nonce)
        if point.y.isOdd { nonce = SchnorrVerifier.order.minus(nonce).value }
        let r = Self.bytes(point.x), tag = Array(SHA256.hash(data: Data("BIP0340/challenge".utf8)))
        let e = U256(Array(SHA256.hash(data: tag + tag + r + keyBytes + message))[...])
        var product = U256(0)
        for i in (0..<256).reversed() {
            product = Self.addN(product, product)
            if e.bit(i) { product = Self.addN(product, secret) }
        }
        return Self.hex(r + Self.bytes(Self.addN(nonce, product)))
    }

    private static func times(_ n: SchnorrVerifier.U256) -> (x: SchnorrVerifier.U256, y: SchnorrVerifier.U256) {
        SchnorrVerifier.Point.sum(n, .generator, U256(0), .infinity).affine!
    }

    /// x + y modulo the curve's order.
    private static func addN(_ x: SchnorrVerifier.U256, _ y: SchnorrVerifier.U256) -> SchnorrVerifier.U256 {
        let (sum, carry) = x.plus(y), (less, borrow) = sum.minus(SchnorrVerifier.order)
        return carry || !borrow ? less : sum
    }

    private static func bytes(_ n: SchnorrVerifier.U256) -> [UInt8] {
        [n.d, n.c, n.b, n.a].flatMap { word in (0..<8).reversed().map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
    }

    private static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}
