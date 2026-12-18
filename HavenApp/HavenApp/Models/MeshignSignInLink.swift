import Foundation

/// Same-phone sign-in with Meshign, no pasting (spec §1.1): Nostr Vault opens
/// `meshign://connect?client=<nip46 client pubkey hex>&name=Nostr%20Vault&return=nostrvault://signer`;
/// on Allow, Meshign pre-binds that client pubkey and opens
/// `nostrvault://signer?link=<bunker link>`.
enum MeshignSignInLink {
    static let returnURL = "nostrvault://signer"
    /// How long a started sign-in waits for Meshign's answer.
    static let pendingLife: TimeInterval = 300

    static func connectURL(clientPubkey: String) -> URL? {
        guard clientPubkey.count == 64, clientPubkey.allSatisfy({ "0123456789abcdef".contains($0) }) else { return nil }
        return URL(string: "meshign://connect?client=\(clientPubkey)&name=\(strict("Nostr Vault"))"
                   + "&return=\(strict(returnURL))")
    }

    /// Percent-encodes everything but RFC 3986 unreserved characters.
    static func strict(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// Whether `url` is Meshign's answer at all (`nostrvault://signer…`).
    static func isReturn(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "nostrvault" && url.host?.lowercased() == "signer"
    }

    /// The bunker link in Meshign's answer: exactly one `link`, and a FIPS
    /// link (Meshign never makes relay links). nil otherwise.
    static func bunkerLink(from url: URL) -> String? {
        guard isReturn(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let links = items.filter { $0.name.lowercased() == "link" }.compactMap(\.value)
        guard links.count == 1, let link = BunkerURI.normalized(links[0]),
              BunkerURI.parse(link)?.isFips == true else { return nil }
        return link
    }
}
