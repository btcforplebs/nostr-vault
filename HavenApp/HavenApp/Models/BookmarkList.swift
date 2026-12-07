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
    /// is shown as bookmarked privately and offers nothing: a tap would add
    /// it to the public tags, making a private bookmark visible to everyone
    /// (Logen 2026-11-02, cd729657). Public wins when it is in both.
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

    /// The private bookmarks: the decrypted content, a JSON array of tags.
    /// Empty when it is anything else.
    static func privateEntries(plaintext: String) -> [Entry] {
        guard let data = plaintext.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[Any]] else { return [] }
        return entries(array.map { $0.compactMap { $0 as? String } })
    }
}
