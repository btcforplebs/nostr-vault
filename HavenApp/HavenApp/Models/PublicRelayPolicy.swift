import Foundation

/// Which relays someone else may point this device at: public `ws(s)://`
/// hosts only. A tagged person's inbox list, a note author's inbox relays and
/// a group's relay all come from other people, so none of them may make the
/// app dial this device (where the Vault relay listens) or the local network.
///
/// Hosts are compared normalised: lower case, no brackets, no trailing dot,
/// so `localhost.`, `[::ffff:127.0.0.1]` and `127.0.0.2` are all this device.
/// IP literals are classified with `PrivateHostGuard.isInternal` (the link
/// preview guard), so the two checks never disagree about what is private.
/// Android twin: data/model/PublicRelayPolicy.kt (to add).
enum PublicRelayPolicy {
    /// `host` lower-cased, without `[ ]` and without a trailing dot.
    static func normalizedHost(_ host: String) -> String {
        var h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// This device, however it is spelled: `localhost` (and `*.localhost`),
    /// all of 127/8, 0.0.0.0, `::`, `::1` and IPv4-mapped loopback.
    static func isLoopback(_ host: String) -> Bool {
        let h = normalizedHost(host)
        if h == "localhost" || h.hasSuffix(".localhost") { return true }
        if let v4 = PrivateHostGuard.ipv4Bytes(h) { return v4[0] == 127 || v4.allSatisfy { $0 == 0 } }
        guard h.contains(":"), let v6 = PrivateHostGuard.ipv6Bytes(h) else { return false }
        if v6[0..<15].allSatisfy({ $0 == 0 }) && (v6[15] == 0 || v6[15] == 1) { return true }
        let mapped = v6[0..<10].allSatisfy { $0 == 0 } && v6[10] == 0xFF && v6[11] == 0xFF
        return mapped && (v6[12] == 127 || v6[12..<16].allSatisfy { $0 == 0 })
    }

    /// Loopback, LAN, link-local or a local-only name (`.local`, `.lan`, a
    /// single label…): anything that isn't a host on the public internet.
    static func isPrivateNetwork(_ host: String) -> Bool {
        let h = normalizedHost(host)
        if h.isEmpty || isLoopback(h) { return true }
        let literal = h.contains(":") ? "[\(h)]" : h
        guard let url = URL(string: "https://\(literal)/") else { return true }
        return !PrivateHostGuard.allows(url)
    }

    /// True when `relay` is a `ws://` or `wss://` URL on a public host.
    static func allows(_ relay: String) -> Bool {
        let trimmed = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "wss" || scheme == "ws",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil
        else { return false }
        return !FipsURL.isFipsHost(normalizedHost(host)) && !isPrivateNetwork(host)
    }
}
