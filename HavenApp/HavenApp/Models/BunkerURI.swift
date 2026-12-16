import Foundation

/// Parsing for NIP-46 `bunker://` connection strings.
///
/// Pure Foundation and free of app types so it can be unit tested (see
/// `MediaLogicTests`) and called from anywhere, including a QR scanner
/// callback that needs to decide whether a scanned code is usable before it
/// touches the field.
enum BunkerURI {
    struct Info: Equatable {
        let signerPubkey: String
        /// Empty for a FIPS link, which names no relay.
        let relayURL: String
        let secret: String
        /// The signer's FIPS node (`fips=`), for a FIPS-only signer; empty otherwise.
        var fipsNode: String = ""
        /// UDP addresses to dial that node at (`fips_addr=`, repeatable; at least one).
        var fipsAddrs: [String] = []

        /// A FIPS link: reached over the mesh, never a relay.
        var isFips: Bool { !fipsNode.isEmpty }
    }

    /// Parses a bunker connection string, or returns nil if it is not one.
    /// Accepts the single-slash `bunker:` spelling some signers emit.
    static func parse(_ uri: String) -> Info? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)

        var workingURI = trimmed
        if trimmed.hasPrefix("bunker://") {
            // standard format
        } else if trimmed.hasPrefix("bunker:") {
            let suffix = trimmed.dropFirst("bunker:".count)
            workingURI = "bunker://\(suffix)"
        } else {
            return nil
        }

        guard let components = URLComponents(string: workingURI) else { return nil }

        let signerPubkey = components.host ?? components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !signerPubkey.isEmpty,
              signerPubkey.count == 64,
              signerPubkey.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            return nil
        }

        guard let queryItems = components.queryItems else { return nil }
        let secret = queryItems.first(where: { $0.name == "secret" })?.value ?? ""

        // FIPS-only signer (Clave FIPS): the node's npub and where to dial it.
        if let node = queryItems.first(where: { $0.name == "fips" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines), !node.isEmpty {
            guard node.hasPrefix("npub1"), node.count == 63,
                  node.dropFirst(5).allSatisfy({ "023456789acdefghjklmnpqrstuvwxyz".contains($0) }) else { return nil }
            let addrs = queryItems.filter { $0.name == "fips_addr" }
                .compactMap { $0.value?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter(isHostPort)
            // No address = the node could only be found through Nostr: refused,
            // the signer path never touches a relay (Tron, #3816 item 1).
            guard !addrs.isEmpty else { return nil }
            return Info(signerPubkey: signerPubkey, relayURL: "", secret: secret, fipsNode: node, fipsAddrs: addrs)
        }

        guard let relayString = queryItems.first(where: { $0.name == "relay" })?.value,
              !relayString.isEmpty else {
            return nil
        }

        return Info(
            signerPubkey: signerPubkey,
            relayURL: relayString.trimmingCharacters(in: .whitespacesAndNewlines),
            secret: secret
        )
    }

    /// `host:port` with a port 1-65535 and a plain host (IP, [IPv6] or DNS name).
    static func isHostPort(_ s: String) -> Bool {
        guard let colon = s.lastIndex(of: ":"), let port = Int(s[s.index(after: colon)...]),
              (1...65535).contains(port) else { return false }
        var host = String(s[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-:"))
        return !host.isEmpty && host.unicodeScalars.allSatisfy { ok.contains($0) && $0.isASCII }
    }

    /// The link Go logs in with: a FIPS link's relay is the loopback URL of
    /// the mesh path to the signer (`meshRelay`); every other part is kept.
    static func withMeshRelay(_ uri: String, meshRelay: String) -> String? {
        guard var c = URLComponents(string: uri.hasPrefix("bunker:") && !uri.hasPrefix("bunker://")
                                    ? "bunker://" + uri.dropFirst("bunker:".count) : uri) else { return nil }
        var items = (c.queryItems ?? []).filter { !["relay", "fips", "fips_addr"].contains($0.name) }
        items.insert(URLQueryItem(name: "relay", value: meshRelay), at: 0)
        c.queryItems = items
        return c.string
    }

    /// Normalises text that is meant to be a bunker connection string — pasted,
    /// or scanned off a signer's QR code — and returns nil when it is not one,
    /// so a wrong code can be rejected at the field instead of failing on
    /// Connect.
    static func normalized(_ raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.lowercased().hasPrefix("nostr:") {
            candidate = String(candidate.dropFirst("nostr:".count))
        }
        if candidate.hasPrefix("bunker:") && !candidate.hasPrefix("bunker://") {
            candidate = "bunker://" + candidate.dropFirst("bunker:".count)
        }
        guard parse(candidate) != nil else { return nil }
        return candidate
    }
}
