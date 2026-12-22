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

        // Hex is case-insensitive; we keep it lowercase.
        let signerPubkey = (components.host ?? components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        guard !signerPubkey.isEmpty,
              signerPubkey.count == 64,
              signerPubkey.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            return nil
        }

        guard let queryItems = components.queryItems else { return nil }

        // FIPS-only signer (Meshign / Clave FIPS): the node's npub and how to
        // reach it. Keys are matched case-insensitively and after decoding
        // (`FIPS=`, `%66ips=`), as `namesFips` does, so a link can't hide its
        // FIPS part from one check and show it to another.
        if namesFips(trimmed) {
            // A bad escape (`%zz`) is a broken link; URLComponents would quietly re-escape it.
            guard hasOnlyGoodEscapes(trimmed) else { return nil }
            return parseFips(components.percentEncodedQueryItems ?? [], signerPubkey: signerPubkey)
        }

        let secret = queryItems.first(where: { $0.name == "secret" })?.value ?? ""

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

    /// A FIPS link's parts, or nil when any of them is broken (fips-signer-kit
    /// `vectors/links.json`): a bad or missing node, one bad address, more
    /// than four, a bad port, neither an address nor a port, or `fips`,
    /// `fips_port` or `secret` given twice (no first- or last-wins: two
    /// answers is a broken link). A `relay=` beside it is never dialed.
    private static func parseFips(_ encodedItems: [URLQueryItem], signerPubkey: String) -> Info? {
        var single: [String: String] = [:]
        var addrs: [String] = []
        for item in encodedItems {
            // A bad escape (`%zz`) is a broken link, never kept as text.
            guard let name = item.name.removingPercentEncoding,
                  let raw = (item.value ?? "").removingPercentEncoding else { return nil }
            let key = name.trimmingCharacters(in: .whitespaces).lowercased()
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch key {
            case "fips_addr":
                addrs.append(value)
            case "fips", "fips_port", "secret":
                guard single[key] == nil else { return nil }
                single[key] = value
            default:
                continue
            }
        }
        guard let node = single["fips"], node.hasPrefix("npub1"), node.count == 63,
              node.dropFirst(5).allSatisfy({ "023456789acdefghjklmnpqrstuvwxyz".contains($0) }) else { return nil }
        // Each address is dialed over UDP, so whoever wrote the link would
        // choose where this device sends packets. Only a few private or
        // mesh IPs; one that is not makes the whole link broken (Tron's
        // Clave FIPS audit N1).
        guard addrs.count <= maxFipsAddrs, addrs.allSatisfy(isMeshHostPort) else { return nil }
        var port: UInt16?
        if let t = single["fips_port"] {
            // A port that is there but bad is a broken link, not port 80.
            guard t.allSatisfy(\.isASCII), t.allSatisfy(\.isNumber), let p = UInt16(t), p > 0 else { return nil }
            port = p
        }
        // Neither an address nor a port: not a link either form knows how
        // to dial. (A port-only link is routed by npub; the signer is never
        // looked up through Nostr, Tron #3816 item 1.)
        guard !addrs.isEmpty || port != nil else { return nil }
        return Info(signerPubkey: signerPubkey, relayURL: "", secret: single["secret"] ?? "",
                    fipsNode: node, fipsAddrs: addrs, fipsPort: port ?? 80)
    }

    /// Every `%` starts a two-hex-digit escape.
    static func hasOnlyGoodEscapes(_ s: String) -> Bool {
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "%") {
                guard i + 2 < b.count, isHex(b[i + 1]), isHex(b[i + 2]) else { return false }
                i += 3
            } else {
                i += 1
            }
        }
        return true
    }

    private static func isHex(_ c: UInt8) -> Bool {
        (0x30...0x39).contains(c) || (0x41...0x46).contains(c) || (0x61...0x66).contains(c)
    }

    /// The most `fips_addr` entries a link may carry.
    static let maxFipsAddrs = 4

    /// `ip:port` (IPv6 as `[ip]:port`) with a port 1-65535 and an IP that
    /// stays off the internet: 10/8, 172.16/12, 192.168/16, 100.64/10
    /// (carrier NAT, Tailscale), or IPv6 fc00::/7 (which holds the FIPS mesh's
    /// fd::/8). No DNS names, no public, loopback or link-local addresses.
    /// Twin of `FipsSignerLink.isMeshHostPort` on Android.
    static func isMeshHostPort(_ s: String) -> Bool {
        guard let colon = s.lastIndex(of: ":") else { return false }
        let portText = s[s.index(after: colon)...]
        guard !portText.isEmpty, portText.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(portText), (1...65535).contains(port) else { return false }
        let host = String(s[..<colon])
        if host.hasPrefix("["), host.hasSuffix("]") {
            guard let b = ipBytes(String(host.dropFirst().dropLast()), v6: true) else { return false }
            return b[0] & 0xfe == 0xfc
        }
        guard let b = ipBytes(host, v6: false) else { return false }
        return b[0] == 10
            || (b[0] == 172 && b[1] & 0xf0 == 16)
            || (b[0] == 192 && b[1] == 168)
            || (b[0] == 100 && b[1] & 0xc0 == 64)
    }

    /// A literal IP's bytes, or nil (a name, or the other family).
    private static func ipBytes(_ host: String, v6: Bool) -> [UInt8]? {
        // No zone id (`%en0`): inet_pton takes one, Android refuses it.
        guard !host.isEmpty, host.allSatisfy(\.isASCII), !host.contains("%") else { return nil }
        if v6 {
            var a = in6_addr()
            guard inet_pton(AF_INET6, host, &a) == 1 else { return nil }
            return withUnsafeBytes(of: a) { Array($0) }
        }
        var a = in_addr()
        guard inet_pton(AF_INET, host, &a) == 1 else { return nil }
        let b = withUnsafeBytes(of: a) { Array($0) }
        // Dotted decimal as written by the signer, no leading zeros (010.x).
        return b.map(String.init).joined(separator: ".") == host ? b : nil
    }

    /// Whether `uri` names a FIPS part at all (`fips`, `fips_addr`,
    /// `fips_port`), parseable or not. A link that does but fails `parse` is
    /// a broken FIPS link: it is refused, never sent on to Go, whose relay=
    /// it may still carry (Tron's Clave FIPS audit N6).
    static func namesFips(_ uri: String) -> Bool {
        let text = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a bunker link can name a FIPS signer (a web page's ?fips= can't).
        guard text.lowercased().hasPrefix("bunker:"), let q = text.firstIndex(of: "?") else { return false }
        return text[text.index(after: q)...].split(separator: "&").contains { part in
            let rawKey = String(part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            let key = (rawKey.removingPercentEncoding ?? rawKey).trimmingCharacters(in: .whitespaces).lowercased()
            return ["fips", "fips_addr", "fips_port"].contains(key)
        }
    }

    /// The link Go logs in with: a FIPS link's relay is the loopback URL of
    /// the mesh path to the signer (`meshRelay`); every other part is kept.
    static func withMeshRelay(_ uri: String, meshRelay: String) -> String? {
        guard var c = URLComponents(string: uri.hasPrefix("bunker:") && !uri.hasPrefix("bunker://")
                                    ? "bunker://" + uri.dropFirst("bunker:".count) : uri) else { return nil }
        var items = (c.queryItems ?? []).filter {
            !["relay", "fips", "fips_addr", "fips_port", "mesh"].contains($0.name.trimmingCharacters(in: .whitespaces).lowercased())
        }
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
