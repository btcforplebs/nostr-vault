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
            let name = tag.count >= 4 ? GroupInfo.cleanName(tag[3]) : ""
            out.append(Entry(ref: ref, name: name.isEmpty ? nil : name))
        }
        return out
    }

    /// `["group", id, relay, name?]` for each entry, in order.
    static func tags(_ entries: [Entry]) -> [[String]] {
        entries.map { e in
            let name = e.name.map(GroupInfo.cleanName) ?? ""
            return ["group", e.ref.groupId, e.ref.relayURL] + (name.isEmpty ? [] : [name])
        }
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

    // MARK: - Private part (NIP-51 encrypted content)

    /// A private or closed group's entry goes in the list's encrypted
    /// content, never its public tags: anyone can read the tags, and they'd
    /// show who is in a group its relay keeps hidden.
    ///
    /// Returns the new public and private tags: `leaves` dropped from both,
    /// each join added where `hidden` says, and (with `move`) every public
    /// entry for a hidden group moved into the private part, name kept.
    /// Every other tag, public or private, stays as it was. `move` is off
    /// when the private part couldn't be opened here, so nothing is moved
    /// into a part that won't be written.
    static func edit(tags: [[String]], privateTags: [[String]], joins: [Entry], leaves: Set<GroupRef>,
                     move: Bool = true, hidden: (GroupRef) -> Bool) -> (tags: [[String]], privateTags: [[String]]) {
        var pub = tags, priv = privateTags
        for ref in leaves {
            pub = removing(ref, from: pub)
            priv = removing(ref, from: priv)
        }
        for entry in joins where !leaves.contains(entry.ref) {
            if hidden(entry.ref) {
                // It can't go in the private part, so its public entry (if any) stays.
                guard move else { continue }
                pub = removing(entry.ref, from: pub)
                priv = adding(entry, to: priv)
            } else if !priv.contains(where: { names($0, entry.ref) }) {
                pub = adding(entry, to: pub)
            }
        }
        if move {
            for entry in entries(tags: pub, allowLoopbackWS: true) where hidden(entry.ref) {
                let tag = pub.first { names($0, entry.ref) }
                pub = removing(entry.ref, from: pub)
                if !priv.contains(where: { names($0, entry.ref) }), let tag { priv.append(tag) }
            }
        }
        return (pub, priv)
    }

    /// Whether `tags` (the public part) lists a group `hidden` says is private or closed.
    static func listsHidden(_ tags: [[String]], hidden: (GroupRef) -> Bool) -> Bool {
        entries(tags: tags, allowLoopbackWS: true).contains { hidden($0.ref) }
    }

    /// The decrypted content as tags: a JSON array of tags. Anything else
    /// is nil, so a write never replaces a private part it couldn't read.
    /// Blank is nil too, not "no entries" (that is "[]"): a signer can answer
    /// with nothing, and taking that for an empty list would write over every
    /// private entry.
    static func privateTags(plaintext: String) -> [[String]]? {
        let t = plaintext.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard let data = t.data(using: .utf8),
              let tags = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
        return tags
    }

    /// The private part of `content`: [] when there is none, nil when it can't
    /// be opened. `decrypt` takes the text and whether it is NIP-04.
    static func openPrivate(_ content: String, decrypt: (String, Bool) async throws -> String) async -> [[String]]? {
        guard !content.isEmpty else { return [] }
        guard let plain = try? await decrypt(content, content.contains("?iv=")) else { return nil }
        return privateTags(plaintext: plain)
    }

    /// The joins and leaves made to the newest list's `tags` and encrypted
    /// `content` (`edit`), with the private part as it then is (nil when it
    /// couldn't be opened). The content goes back as it was when it couldn't
    /// be opened or didn't change; when it can't be sealed, nothing changes.
    ///
    /// `hidden` is nil for a group whose details (39000) haven't come in: a
    /// join of it waits, since its public tag would show a private group's
    /// name to everyone.
    static func rewritten(tags: [[String]], content: String, joins: [Entry], leaves: Set<GroupRef>,
                          hidden: (GroupRef) -> Bool?,
                          decrypt: (String, Bool) async throws -> String,
                          encrypt: (String, Bool) async throws -> String) async
        -> (tags: [[String]], content: String, privateTags: [[String]]?) {
        let base = await openPrivate(content, decrypt: decrypt)
        let edit = edit(tags: tags, privateTags: base ?? [], joins: joins.filter { hidden($0.ref) != nil }, leaves: leaves,
                        move: base != nil, hidden: { hidden($0) ?? false })
        guard let base, edit.privateTags != base else { return (edit.tags, content, base) }
        if edit.privateTags.isEmpty { return (edit.tags, "", []) }
        guard let data = try? JSONEncoder().encode(edit.privateTags),
              let sealed = await ListMerge.sealed(String(decoding: data, as: UTF8.self), nip04: false,
                                                  decrypt: decrypt, encrypt: encrypt) else { return (tags, content, base) }
        return (edit.tags, sealed, edit.privateTags)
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
