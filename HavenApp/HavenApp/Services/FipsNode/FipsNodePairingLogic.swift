import Foundation

/// Pairing Nostr Vault with FIPS Node (fips-apple `docs/PAIRING.md`), the
/// pure part: link A, the pending nonce, link B's checks and the pin rule.
/// The app side (Keychain app key, opening the link, the bridge) is
/// `FipsNodePairing`.
enum FipsNodePairingLogic {
    /// Where FIPS Node sends link B.
    static let returnURL = "nostrvault://fipsnode"
    static let appName = "Nostr Vault"
    /// A pending nonce is good for 5 minutes, once.
    static let pendingLife: TimeInterval = 300

    /// The one pair request in flight: its nonce and the node that signed the
    /// `hello` just before it (`expect_node`, not pinned yet).
    struct Pending: Equatable, Codable {
        let n: String
        let expectNode: String
        let created: Date

        func live(at now: Date) -> Bool {
            let age = now.timeIntervalSince(created)
            return age >= 0 && age < FipsNodePairingLogic.pendingLife
        }
    }

    /// Link A: `fipsnode://pair?app=<npub>&name=Nostr%20Vault&n=<32 hex>&return=nostrvault%3A%2F%2Ffipsnode`.
    static func pairURL(app: String, n: String) -> URL? {
        guard FipsBridgeV2.key(npub: app) != nil, FipsBridgeV2.unhex(n, bytes: 16) != nil else { return nil }
        return URL(string: "fipsnode://pair?app=\(app)&name=\(strict(appName))&n=\(n)&return=\(strict(returnURL))")
    }

    /// Percent-encodes everything but RFC 3986 unreserved characters.
    static func strict(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Whether `url` is a link B at all (`nostrvault://fipsnode…`).
    static func isReturnLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "nostrvault" && url.host?.lowercased() == "fipsnode"
    }

    enum ReturnResult: Equatable {
        /// Pin this node npub.
        case pin(String)
        /// "That wasn't FIPS Node. Nothing was paired."
        case reject
        /// Not ours, or not now (no pending nonce, a different or expired
        /// one, a broken link): dropped with no message.
        case ignore
    }

    static let rejectMessage = "That wasn't FIPS Node. Nothing was paired."

    /// Step 4: pin only if `node == expect_node`, the signature verifies over
    /// SHA256("fipsnode-pair/1" ‖ app ‖ n ‖ node), and `n` is the live pending
    /// nonce. A matching nonce is used up whatever the result.
    static func handleReturn(_ url: URL, pending: inout Pending?, appX: Data, now: Date,
                             verify: (Data, Data, Data) -> Bool) -> ReturnResult {
        guard isReturnLink(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return .ignore }
        var values: [String: String] = [:]
        for item in items {
            let k = item.name.lowercased()
            // A repeated key is a broken link, not first- or last-wins.
            guard values[k] == nil else { return .ignore }
            values[k] = item.value ?? ""
        }
        guard let p = pending, p.live(at: now), let n = values["n"], n == p.n,
              let nBytes = FipsBridgeV2.unhex(n, bytes: 16) else {
            if let p = pending, !p.live(at: now) { pending = nil }
            return .ignore
        }
        pending = nil
        guard let node = values["node"], node == p.expectNode, let nodeX = FipsBridgeV2.key(npub: node),
              let sig = values["sig"].flatMap({ FipsBridgeV2.unhex($0, bytes: 64) }),
              verify(nodeX, FipsBridgeV2.pairDigest(app: appX, n: nBytes, node: nodeX), sig)
        else { return .reject }
        return .pin(node)
    }
}
