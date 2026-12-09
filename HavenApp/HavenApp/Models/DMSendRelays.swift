import Foundation

/// Where a private message (NIP-17 gift wrap, or a NIP-04 kind 4) is sent:
/// the recipient's message inbox (kind 10050); if they published none, the
/// inbox in their relay list (10002 read); failing both, your own write
/// relays. At most `max` relays, from one source, the same on every platform
/// (Android DMSendRelays.kt, web net/dms.js). The recipient's lists are
/// theirs to write, so only public relays count (`PublicRelayPolicy`):
/// never this device, the local network or the mesh. A list with none
/// falls through to the next source. Your own write relays keep only the
/// loopback rule.
enum DMSendRelays {
    /// Message inbox relays per send.
    static let max = 3

    static func pick(dmInbox: [String]?, inbox: [String]?, ownWrite: [String]) -> [String] {
        let dm = theirs(dmInbox ?? [])
        if !dm.isEmpty { return dm }
        let general = theirs(inbox ?? [])
        if !general.isEmpty { return general }
        return reachable(ownWrite)
    }

    /// Someone else's `relays`: public ones only (`PublicRelayPolicy`), then as `reachable`.
    static func theirs(_ relays: [String]) -> [String] {
        reachable(relays.filter(PublicRelayPolicy.allows))
    }

    /// `relays` without loopback, blanks and repeats, at most `max`.
    static func reachable(_ relays: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in relays {
            var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") { url.removeLast() }
            guard !url.isEmpty, !isLoopback(url), seen.insert(url.lowercased()).inserted else { continue }
            out.append(url)
            if out.count == max { break }
        }
        return out
    }

    private static func isLoopback(_ url: String) -> Bool {
        let u = url.lowercased()
        return u.contains("127.0.0.1") || u.contains("localhost") || u.contains("[::1]") || u.contains("0.0.0.0")
    }
}
