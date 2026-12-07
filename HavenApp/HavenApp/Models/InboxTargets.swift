import Foundation

/// NIP-65 delivery: a reply, reaction, repost or poll goes to the inbox
/// (kind 10002 read) relays of every person it tags, so they see it even
/// when they don't read the author's outboxes. Was only the first `p` tag
/// (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §5.2). Twin of
/// InboxTargets.kt. Pure: NostrService+Broadcast does the sending.
enum InboxTargets {
    /// Tagged people who get an inbox copy, at most.
    static let maxPeople = 12
    /// Inbox relays per tagged person, at most (their first ones).
    static let relaysPerPerson = 3
    /// How long the send waits for a tagged person's unknown relay list
    /// before going without it.
    static let unknownListWait: TimeInterval = 3

    /// Notes, reposts, reactions, generic reposts, comments, polls and poll
    /// votes. Not DMs (their own kind 10050 path), not profiles or lists.
    static let kinds: Set<Int> = [1, 6, 7, 16, 1111, 1068, 1018]

    /// The people `tags` points at, in tag order: `p` tags only, each once,
    /// never `selfPubkey`, at most `maxPeople`. Empty for other kinds.
    static func people(kind: Int, tags: [[String]], selfPubkey: String) -> [String] {
        guard kinds.contains(kind) else { return [] }
        let me = selfPubkey.lowercased()
        var seen = Set<String>()
        var out: [String] = []
        for tag in tags where tag.count >= 2 && tag[0] == "p" {
            let pk = tag[1].lowercased()
            guard isHexKey(pk), pk != me, seen.insert(pk).inserted else { continue }
            out.append(pk)
            if out.count == maxPeople { break }
        }
        return out
    }

    /// The relays to send to: each person's first `relaysPerPerson` inbox
    /// relays, each relay once, minus `alreadySent` (the author's own
    /// broadcast list, which gets the event anyway). People with no known
    /// list add nothing.
    static func relays(for people: [String], inboxes: [String: [String]], alreadySent: [String]) -> [String] {
        var seen = Set(alreadySent.map(key))
        var out: [String] = []
        for person in people {
            let theirs = clean(inboxes[person] ?? [])
            for relay in theirs.prefix(relaysPerPerson) where seen.insert(key(relay)).inserted {
                out.append(relay)
            }
        }
        return out
    }

    /// Of `people`, the ones whose inbox list isn't known yet.
    static func unknown(_ people: [String], inboxes: [String: [String]]) -> [String] {
        people.filter { clean(inboxes[$0] ?? []).isEmpty }
    }

    private static func isHexKey(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }

    /// A tagged person's list is theirs to write: only public relays are
    /// kept (`PublicRelayPolicy`), never this device or the local network.
    private static func clean(_ relays: [String]) -> [String] {
        var seen = Set<String>()
        return relays.map(normalized).filter {
            PublicRelayPolicy.allows($0) && seen.insert(key($0)).inserted
        }
    }

    private static func normalized(_ url: String) -> String {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }

    private static func key(_ url: String) -> String { normalized(url).lowercased() }
}
