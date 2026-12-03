import Foundation

/// The account's kind 10009 (NIP-51 "simple groups"): the groups it is in,
/// as `["group", <id>, <relay>, <name>?]` tags. It is the source of truth for
/// the Groups section, so a group joined in another client shows up in NV
/// with no action. Android twin: data/model/groups/GroupList10009.kt.
enum GroupList10009 {
    /// One `group` entry: where the group is, and the name the list gave it.
    struct Entry: Equatable {
        let ref: GroupRef
        let name: String?
    }

    /// Where the list is looked for: the account's own write relays (its
    /// 10002) first, then the relays this app writes to and reads from, and
    /// the profile index relays (as web listRelays). A copy on any one of
    /// them is enough, and `newest` picks among them: asking only a few
    /// relays let an old, empty copy on one of them stand in for the real
    /// list (primal's 2025 10009, Tory e481a243). Blank entries are skipped,
    /// and the same relay spelled twice is asked once.
    static func readRelays(own: [String], write: [String], read: [String], profile: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for url in own + write + read + profile {
            let trimmed = url.trimmingCharacters(in: .whitespaces)
            var key = trimmed.lowercased()
            while key.hasSuffix("/") { key.removeLast() }
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// The newest of several copies of the list, by NIP-01's rule for
    /// replaceable events: later `created_at` wins, and on a tie the lower id.
    /// Copies by another author or of another kind are ignored.
    static func newest(_ events: [GroupWireEvent], author: String) -> GroupWireEvent? {
        let me = author.lowercased()
        return events
            .filter { $0.kind == GroupKinds.simpleGroupsList && $0.pubkey == me }
            .min { a, b in a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id < b.id }
    }

    /// The groups a list names, in its order. A tag that doesn't parse (a
    /// `.fips` relay, a bad id, no relay) is skipped, as is a second tag for
    /// the same group: one bad entry from another client must not hide the rest.
    static func entries(of event: GroupWireEvent, allowLoopbackWS: Bool = false) -> [Entry] {
        entries(tags: event.tags, allowLoopbackWS: allowLoopbackWS)
    }

    /// The same reading for bare tags (the app's own saved copy of the list).
    static func entries(tags: [[String]], allowLoopbackWS: Bool = false) -> [Entry] {
        var seen = Set<GroupRef>()
        var out: [Entry] = []
        for tag in tags where tag.count >= 3 && tag[0] == "group" {
            guard case .success(let ref) = GroupRef.make(relay: tag[2], groupId: tag[1], allowLoopbackWS: allowLoopbackWS),
                  seen.insert(ref).inserted else { continue }
            let name = tag.count >= 4 ? tag[3].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            out.append(Entry(ref: ref, name: name.isEmpty ? nil : name))
        }
        return out
    }

    /// `["group", id, relay, name?]` for each entry, in order.
    static func tags(_ entries: [Entry]) -> [[String]] {
        entries.map { e in ["group", e.ref.groupId, e.ref.relayURL] + (e.name.map { [$0] } ?? []) }
    }

    /// Whether `tag` is a `group` entry for `ref`. Relays are compared after
    /// normalising (so `wss://x/` and `wss://X` match), with the raw string as
    /// a fallback for a relay this app refuses to open.
    static func names(_ tag: [String], _ ref: GroupRef) -> Bool {
        guard tag.count >= 3, tag[0] == "group", tag[1] == ref.groupId else { return false }
        if tag[2] == ref.relayURL { return true }
        if case .success(let other) = GroupRef.make(relay: tag[2], groupId: tag[1], allowLoopbackWS: true) {
            return other == ref
        }
        return false
    }

    /// `tags` with `entry` added at the end, or unchanged when it is already
    /// there. Every other tag (another client's entries, `r` tags, entries
    /// this app can't open) is kept as it was, in order.
    static func adding(_ entry: Entry, to tags: [[String]]) -> [[String]] {
        tags.contains { names($0, entry.ref) } ? tags : tags + Self.tags([entry])
    }

    /// `tags` without any `group` entry for `ref`; every other tag kept as it was.
    static func removing(_ ref: GroupRef, from tags: [[String]]) -> [[String]] {
        tags.filter { !names($0, ref) }
    }

    /// The rows to show: the published list without the groups left here,
    /// then groups joined here that it doesn't have yet. Joins and leaves made
    /// on this device count until the published list catches up with them.
    static func merged(remote: [Entry], joins: [Entry], leaves: Set<GroupRef>) -> [Entry] {
        var seen = Set<GroupRef>()
        var out: [Entry] = []
        for e in remote + joins where !leaves.contains(e.ref) && seen.insert(e.ref).inserted {
            out.append(e)
        }
        return out
    }
}
