import Foundation

/// Where a NIP-29 group lives: its relay and its id on that relay. Two refs
/// are the same group only when both match (an id is local to its relay).
///
/// Every way a group reaches the app goes through `GroupRef.parse`: a pasted
/// `naddr` of kind 39000, NIP-29's `host'groupid`, a relay and id typed
/// apart, and the `group` tags of a kind 10009. One parser, so one set of
/// refusals: a group relay must be `wss://` on a public host, never a `.fips`
/// or mesh address (`FipsHostBlocker`'s promise), so a group can't make the
/// app dial into the mesh or leak an npub to DNS. Android twin:
/// data/model/groups/GroupRef.kt.
struct GroupRef: Hashable, Codable {
    /// Normalised: lowercase `wss://host[:port][/path]`, no trailing slash.
    let relayURL: String
    let groupId: String

    /// NIP-29's `<host>'<group-id>` for a relay at its root. A relay with a
    /// path (`wss://host/a`) is written whole, `wss://host/a'<group-id>`, so
    /// two groups that differ only by path never share a link, a mute or a
    /// read mark. `parse` reads both forms back to the same ref.
    var canonicalId: String { hasPath ? "\(relayURL)'\(groupId)" : "\(host)'\(groupId)" }

    /// The relay URL has a path after its host.
    var hasPath: Bool {
        guard let rest = relayURL.components(separatedBy: "://").last else { return false }
        return rest.contains("/")
    }

    /// The relay's host (with port, if any), for rows and errors.
    var host: String {
        relayURL.components(separatedBy: "://").last.map { String($0.split(separator: "/").first ?? "") } ?? relayURL
    }

    enum ParseError: Error, Equatable {
        /// Not an naddr of kind 39000, a `host'id`, or a relay and id.
        case notAGroup
        /// The naddr names no relay to find the group on.
        case noRelay
        /// Not a usable relay address.
        case badRelay
        /// `ws://` (unencrypted) on a host that isn't this device.
        case insecureRelay
        /// A `.fips` or mesh address.
        case meshRelay
        /// This device (127.0.0.1, localhost, ::1, 0.0.0.0), where the Vault relay listens.
        case loopbackRelay
        /// The local network (192.168.x, 10.x, .local…), not a public relay.
        case privateRelay
        /// The id has characters NIP-29 doesn't allow, or is too long.
        case badId
    }

    /// NIP-29 group ids: `a-z0-9-_`. Upper case is accepted (some relays use
    /// it) but nothing that would need escaping in a tag or a URL.
    static let maxIdLength = 128

    /// A relay and id as typed. `allowLoopbackWS` lets `ws://127.0.0.1`,
    /// `ws://localhost` and `ws://[::1]` through; only debug builds pass it,
    /// for the local test relay.
    static func make(relay: String, groupId: String, allowLoopbackWS: Bool = false) -> Result<GroupRef, ParseError> {
        let id = groupId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidId(id) else { return .failure(.badId) }
        switch normalizeRelay(relay, allowLoopbackWS: allowLoopbackWS) {
        case .success(let url): return .success(GroupRef(relayURL: url, groupId: id))
        case .failure(let error): return .failure(error)
        }
    }

    /// A pasted reference: `naddr1…` (kind 39000; `nostr:` allowed), or
    /// `host'groupid` (`wss://` assumed). Whitespace around it is ignored.
    static func parse(_ text: String, allowLoopbackWS: Bool = false) -> Result<GroupRef, ParseError> {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("nostr:") { value = String(value.dropFirst(6)) }
        if value.lowercased().hasPrefix("naddr1") { return parseNaddr(value, allowLoopbackWS: allowLoopbackWS) }
        let parts = value.split(separator: "'", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return .failure(.notAGroup) }
        let host = String(parts[0])
        let relay = host.contains("://") ? host : "wss://" + host
        return make(relay: relay, groupId: String(parts[1]), allowLoopbackWS: allowLoopbackWS)
    }

    private static func parseNaddr(_ value: String, allowLoopbackWS: Bool) -> Result<GroupRef, ParseError> {
        guard let decoded = Bech32.decode(value.lowercased()), decoded.hrp == "naddr" else { return .failure(.notAGroup) }
        var dTag: String?
        var relays: [String] = []
        var kind: UInt32?
        for entry in QuoteReference.tlvEntries(decoded.data) {
            switch entry.type {
            case 0:
                let text = String(decoding: entry.value, as: UTF8.self)
                guard Data(text.utf8) == entry.value else { return .failure(.notAGroup) }
                dTag = text
            case 1:
                let text = String(decoding: entry.value, as: UTF8.self)
                if Data(text.utf8) == entry.value { relays.append(text) }
            case 3 where entry.value.count == 4:
                kind = entry.value.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            default: break
            }
        }
        guard kind == UInt32(GroupKinds.metadata), let dTag else { return .failure(.notAGroup) }
        guard let relay = relays.first else { return .failure(.noRelay) }
        return make(relay: relay, groupId: dTag, allowLoopbackWS: allowLoopbackWS)
    }

    static func isValidId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= maxIdLength else { return false }
        return id.unicodeScalars.allSatisfy { s in
            ("a"..."z").contains(s) || ("A"..."Z").contains(s) || ("0"..."9").contains(s) || s == "-" || s == "_"
        }
    }

    /// The relay in `text` when it is only that: `wss://relay.example`, or
    /// its host alone. nil for a link, a `host'id`, or an address refused above.
    static func relayAlone(_ text: String, allowLoopbackWS: Bool = false) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("'"), !text.contains(where: \.isWhitespace) else { return nil }
        guard text.contains("://") || (text.contains(".") && !text.contains(":")) else { return nil }
        return try? normalizeRelay(text.contains("://") ? text : "wss://" + text, allowLoopbackWS: allowLoopbackWS).get()
    }

    static func normalizeRelay(_ raw: String, allowLoopbackWS: Bool) -> Result<String, ParseError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              // IPv6 hosts may come back bracketed ("[::1]"): compare and rebuild them bare.
              // A trailing dot names the same host ("relay.example." is "relay.example").
              case let host = PublicRelayPolicy.normalizedHost(parts.host ?? ""), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { return .failure(.badRelay) }
        if FipsURL.isFipsHost(host) { return .failure(.meshRelay) }
        // This device's own relays (the Vault) listen on loopback: a group
        // must never point the app at them, over ws or wss.
        let loopback = PublicRelayPolicy.isLoopback(host)
        if loopback, !allowLoopbackWS { return .failure(.loopbackRelay) }
        switch scheme {
        case "wss": break
        case "ws":
            guard allowLoopbackWS, loopback else { return .failure(.insecureRelay) }
        case "fipsmesh", FipsURL.scheme: return .failure(.meshRelay)
        default: return .failure(.badRelay)
        }
        // Nor at the local network: a group from someone else must not make
        // the device call a router or a box on the LAN.
        if !loopback, PublicRelayPolicy.isPrivateNetwork(host) { return .failure(.privateRelay) }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let hostPart = host.contains(":") ? "[\(host)]" : host
        let port = parts.port.map { ":\($0)" } ?? ""
        return .success("\(scheme)://\(hostPart)\(port)\(path)")
    }
}

/// The NIP-29 kinds the app reads and writes.
enum GroupKinds {
    static let chat = 9
    static let reaction = 7
    static let deletion = 5
    static let putUser = 9000
    static let removeUser = 9001
    static let joinRequest = 9021
    static let leaveRequest = 9022
    static let simpleGroupsList = 10009
    static let metadata = 39000
    static let admins = 39001
    static let members = 39002
}
