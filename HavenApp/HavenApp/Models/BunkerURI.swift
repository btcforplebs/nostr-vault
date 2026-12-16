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
        /// UDP addresses to dial that node at (`fips_addr=`, repeatable). Empty
        /// for a link that names only a port: the node is then found by its
        /// npub over the mesh (through the fixed public seeds, never Nostr).
        var fipsAddrs: [String] = []
        /// The mesh TCP port the signer listens on (`fips_port=`); 80 for older
        /// links, which name addresses and no port.
        var fipsPort: UInt16 = 80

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
            var port: UInt16?
            if let raw = queryItems.first(where: { $0.name == "fips_port" })?.value {
                // A port that is there but bad is a broken link, not port 80.
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.allSatisfy(\.isASCII), t.allSatisfy(\.isNumber), let p = UInt16(t), p > 0 else { return nil }
                port = p
            }
            // Neither an address nor a port: not a link either form knows how
            // to dial. (A port-only link is routed by npub through the public
            // seeds; the signer is never looked up through Nostr, Tron #3816 item 1.)
            guard !addrs.isEmpty || port != nil else { return nil }
            return Info(signerPubkey: signerPubkey, relayURL: "", secret: secret,
                        fipsNode: node, fipsAddrs: addrs, fipsPort: port ?? 80)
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
        var items = (c.queryItems ?? []).filter { !["relay", "fips", "fips_addr", "fips_port", "mesh"].contains($0.name) }
        items.insert(URLQueryItem(name: "relay", value: meshRelay), at: 0)
        // Tells Go this signer may be a locked phone waking up: a longer
        // first-connect wait (haven-go nip46_connect_wait.go).
        items.append(URLQueryItem(name: "mesh", value: "1"))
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
