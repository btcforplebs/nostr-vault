import Foundation

/// Where a thread's replies and reactions are read: this device's relay and
/// your read relays, plus the first 3 inbox (kind 10002 read) relays of the
/// note's author. NIP-65 senders put replies and reactions in the author's
/// inbox, so reading only your own relays missed them
/// (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §1a). Twin of the Android
/// NostrServiceFetching thread read.
enum ThreadReadRelays {
    /// Inbox relays of the author asked, at most (their first ones).
    static let authorInboxRelays = 3

    /// The root note's author, from what the opened note says: itself when
    /// it is the root; else the root tag's pubkey (NIP-22 `P`, NIP-10 fifth
    /// slot); else the first `p` (NIP-10 replies copy the thread starter
    /// first). nil when the note names nobody. Same order as Android
    /// `NIP10Thread.rootAuthor`.
    static func rootAuthor(noteId: String, notePubkey: String, kind: Int, tags: [[String]], rootId: String) -> String? {
        if rootId == noteId { return notePubkey }
        if kind == NIP10Thread.commentKind {
            if let p = tags.first(where: { $0.count >= 2 && $0[0] == "P" && isHexKey($0[1]) }) { return p[1].lowercased() }
        } else if let root = tags.first(where: { $0.count >= 5 && $0[0] == "e" && $0[1] == rootId && isHexKey($0[4]) }) {
            return root[4].lowercased()
        }
        return tags.first(where: { $0.count >= 2 && $0[0] == "p" && isHexKey($0[1]) })?[1].lowercased()
    }

    /// `local`, then `read`, then the author's first inbox relays; each
    /// relay once, in that order. The author's relays are theirs to write,
    /// so only public ones count (`PublicRelayPolicy`, as InboxTargets):
    /// never this device or the local network. `local` and `read` are yours.
    static func urls(local: String?, read: [String], authorInbox: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func add(_ relay: String) {
            var u = relay.trimmingCharacters(in: .whitespacesAndNewlines)
            while u.hasSuffix("/") { u.removeLast() }
            let l = u.lowercased()
            guard l.hasPrefix("wss://") || l.hasPrefix("ws://"), seen.insert(l).inserted else { return }
            out.append(u)
        }
        if let local { add(local) }
        read.forEach(add)
        authorInbox.filter(PublicRelayPolicy.allows).prefix(authorInboxRelays).forEach(add)
        return out
    }

    private static func isHexKey(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }
}
