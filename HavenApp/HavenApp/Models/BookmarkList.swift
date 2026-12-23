import Foundation

/// NIP-51 bookmarks (kind 10003): the `e` tags for notes and `a` tags for
/// articles and other addressable events, public in the tags and private in
/// the encrypted content. A bookmark tap changes one entry and keeps every
/// other tag as it is (Logen 2026-11-02, plan db0353a6). Twin of Android
/// `BookmarkList.kt`.
enum BookmarkList {
    static let kind = 10003

    enum Entry: Hashable {
        /// A note by event id (lowercase hex).
        case event(String)
        /// An addressable event by "kind:pubkey:d".
        case address(String)

        var tag: [String] {
            switch self {
            case .event(let id): return ["e", id]
            case .address(let coordinate): return ["a", coordinate]
            }
        }

        /// The `a` coordinate's parts, for fetching it.
        var coordinate: (kind: Int, pubkey: String, d: String)? {
            guard case .address(let value) = self else { return nil }
            let parts = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, let kind = Int(parts[0]) else { return nil }
            return (kind, parts[1], parts[2])
        }
    }

    /// The entry for an event: its address when it is addressable (kinds
    /// 30000-39999, so an edited article stays bookmarked), else its id.
    static func entry(id: String, pubkey: String, kind: Int, tags: [[String]]) -> Entry {
        if (30000..<40000).contains(kind) {
            let d = tags.first { $0.count >= 2 && $0[0] == "d" }?[1] ?? ""
            return .address("\(kind):\(pubkey.lowercased()):\(d)")
        }
        return .event(id.lowercased())
    }

    /// The `e` or `a` tag as an entry; nil for any other tag.
    static func entry(tag: [String]) -> Entry? {
        guard tag.count >= 2, !tag[1].isEmpty else { return nil }
        switch tag[0] {
        case "e": return .event(tag[1].lowercased())
        case "a": return .address(tag[1])
        default: return nil
        }
    }

    /// The bookmarks in `tags`, newest first (NIP-51 appends new entries at
    /// the end), each once.
    static func entries(_ tags: [[String]]) -> [Entry] {
        var seen = Set<Entry>()
        return tags.reversed().compactMap(entry(tag:)).filter { seen.insert($0).inserted }
    }

    static func contains(_ tags: [[String]], _ entry: Entry) -> Bool {
        tags.contains { Self.entry(tag: $0) == entry }
    }

    /// `tags` with `entry` added at the end (`on`) or every copy of it taken
    /// out. Every other tag, unknown ones included, stays where it was, and
    /// adding one already there changes nothing.
    static func toggled(_ tags: [[String]], _ entry: Entry, on: Bool) -> [[String]] {
        if on { return contains(tags, entry) ? tags : tags + [entry.tag] }
        return tags.filter { Self.entry(tag: $0) != entry }
    }

    /// What a note's bookmark control offers. A note only in the private part
    /// is never offered a plain "Bookmark": that tap would make a private
    /// bookmark visible to everyone (Logen 2026-11-02, cd729657). Making it
    /// public is its own, named item. Public wins when it is in both.
    enum MenuState: Equatable { case add, remove, privately }

    static func menuState(publicTags: [[String]], privateEntries: Set<Entry>, _ entry: Entry) -> MenuState {
        if contains(publicTags, entry) { return .remove }
        return privateEntries.contains(entry) ? .privately : .add
    }

    /// `entries` split by where they may be looked up: private ones (in
    /// `privately`) and the rest. A private bookmark's id is itself private,
    /// so it is never asked of a relay that isn't the account's own.
    static func split(_ entries: [Entry], privately: Set<Entry>) -> (shared: [Entry], hidden: [Entry]) {
        (entries.filter { !privately.contains($0) }, entries.filter { privately.contains($0) })
    }

    /// Where private bookmarks this device's vault doesn't hold are asked
    /// for: the account's own relays only (its 10002), never read relays or
    /// defaults, and not the vault again.
    static func privateLookupRelays(own: [String], local: String) -> [String] {
        let skip = local.lowercased()
        var seen = Set<String>()
        return own.filter { url in
            let key = url.lowercased()
            return key != skip && seen.insert(key).inserted
        }
    }
}

// MARK: - Changes

extension BookmarkList {
    /// One tap on a bookmark control, by where the entry ends up.
    enum Change: Equatable {
        /// In the public tags. An entry found in the private part stays there.
        case add
        /// Out of the public tags; the private part is not touched.
        case remove
        /// In the private part only: a new private bookmark, or a public one moved.
        case makePrivate
        /// In the public tags only.
        case makePublic
        /// Out of the private part; the public tags are not touched.
        case removePrivate
    }

    enum Edited: Equatable {
        case list(tags: [[String]], content: String)
        /// The list already says so: nothing to sign.
        case unchanged
        /// `.add` on an entry that is a private bookmark: left private.
        case alreadyPrivate
        /// The private part couldn't be opened, or isn't a list of tags.
        case cannotOpen
        /// The new private part couldn't be encrypted and opened again.
        case cannotSeal
    }

    /// The tags in a private part that was there and has been decrypted; nil
    /// when it isn't a list of tags. Blank is not "none" (a sealed empty list
    /// is "[]"): a signer can answer with nothing, and taking that for an
    /// empty list would write over every private bookmark (Tron, #4037).
    static func privateTags(opened plaintext: String) -> [[String]]? {
        guard !plaintext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return BookmarkShareTags.privateTags(plaintext: plaintext)
    }

    /// `change` made to the newest list's `tags` and encrypted `content`.
    /// Anything but `.list` means nothing may be published. Every other tag,
    /// public or private, goes back as it was.
    ///
    /// The private part is encrypted again with the scheme it came in (NIP-04
    /// when it has "?iv=", else NIP-44; a first one is NIP-44), and must open
    /// again to exactly what was put in, as in `ListMerge.addingPrivate`: a
    /// signer that echoes the text or uses another key never gets published.
    /// An emptied part is sealed as "[]", not dropped, so the vault doesn't
    /// take it for a wipe. `decrypt` and `encrypt` take the text and whether
    /// it is NIP-04.
    /// `checkedNotPrivate`: this very list was opened and the entry isn't in
    /// its private part, so `.add` needn't ask the signer again.
    static func edited(tags: [[String]], content: String, _ entry: Entry, _ change: Change, checkedNotPrivate: Bool = false,
                       decrypt: (String, Bool) async throws -> String,
                       encrypt: (String, Bool) async throws -> String) async -> Edited {
        let ciphertext = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let nip04 = MuteList.isNip04(ciphertext)

        func openPrivate() async -> [[String]]? {
            if ciphertext.isEmpty { return [] }
            guard let plain = try? await decrypt(ciphertext, nip04) else { return nil }
            return privateTags(opened: plain)
        }
        func result(_ newTags: [[String]], _ newContent: String) -> Edited {
            newTags == tags && newContent == content ? .unchanged : .list(tags: newTags, content: newContent)
        }

        switch change {
        case .remove:
            return result(toggled(tags, entry, on: false), content)
        case .add:
            // A private part that can't be opened may hold this very entry:
            // adding it here would show a private bookmark to everyone.
            if !checkedNotPrivate, !contains(tags, entry) {
                guard let held = await openPrivate() else { return .cannotOpen }
                if contains(held, entry) { return .alreadyPrivate }
            }
            return result(toggled(tags, entry, on: true), content)
        case .makePrivate, .makePublic, .removePrivate:
            guard let held = await openPrivate() else { return .cannotOpen }
            var newTags = tags, newHeld = held
            switch change {
            case .makePrivate:
                // The public tag moves as it is, relay hint included.
                if !contains(held, entry) {
                    newHeld.append(tags.first { Self.entry(tag: $0) == entry } ?? entry.tag)
                }
                newTags = toggled(tags, entry, on: false)
            case .makePublic:
                // Only the id or address goes public, never what else the private tag said.
                newHeld = toggled(held, entry, on: false)
                newTags = toggled(tags, entry, on: true)
            default:
                newHeld = toggled(held, entry, on: false)
            }
            if newHeld == held { return result(newTags, content) }
            let plain = BookmarkShareTags.json(newHeld)
            guard BookmarkShareTags.privateTags(plaintext: plain) == newHeld,
                  let sealed = try? await encrypt(plain, nip04), !sealed.isEmpty,
                  MuteList.isNip04(sealed) == nip04,
                  // Readable as it is: not encrypted at all.
                  BookmarkShareTags.privateTags(plaintext: sealed) == nil,
                  let reopened = try? await decrypt(sealed, nip04), reopened == plain else { return .cannotSeal }
            return result(newTags, sealed)
        }
    }
}
