import Foundation

/// From your accounts' reposts and likes to the notes behind them: reading
/// every page, whose each note is, and which ones this device doesn't hold.
/// Pure, so MediaLogicTests compiles this same file.
extension VaultOwnStuff {
    /// One repost or like, as the store has it.
    struct Pointer {
        let id: String
        let pubkey: String
        let createdAt: Int64
        let kind: Int
        let tags: [[String]]
        let content: String
    }

    /// Every item a paged read gives, each once. A read answers 1,000 at
    /// most, and asking for more gives fewer (`LocalRelaySearchPlan`), so the
    /// one read of 1,500 this replaces stopped at the newest 250 likes on
    /// iPhone.
    ///
    /// A page may be two stores' answers put together, up to 1,000 of each.
    /// The next page starts at its 1,000th newest item: a store cut short
    /// there gave nothing older than that, so nothing is stepped over.
    static func everyPage<T>(id: (T) -> String, createdAt: (T) -> Int64,
                             read: (_ until: Int64?) async -> [T]) async -> [T] {
        let limit = LocalRelaySearchPlan.pageLimit
        var seen = Set<String>()
        var all: [T] = []
        var until: Int64?
        for _ in 0..<LocalRelaySearchPlan.maxPages where !Task.isCancelled {
            let page = await read(until)
            all += page.filter { seen.insert(id($0)).inserted }
            // A few short of full may be events that failed their check.
            guard page.count >= limit * 9 / 10 else { break }
            let next = page.map(createdAt).sorted(by: >)[min(page.count, limit) - 1]
            // More than a page in one second: step past it.
            until = next == until ? next - 1 : next
        }
        return all
    }

    /// The notes behind some pointers.
    struct Targets: Equatable {
        /// Reposted notes carried whole in the repost.
        var carried: [Embedded] = []
        /// The other notes' ids, by the account that liked or reposted them,
        /// newest first.
        var wanted: [String: [String]] = [:]
        /// Who liked or reposted each note.
        var givers: [String: Set<String>] = [:]
    }

    /// Only pointers `accounts` (lowercased hex) signed count.
    static func targets(of pointers: [Pointer], accounts: Set<String>) -> Targets {
        var out = Targets()
        var carried = Set<String>()
        var asked: [String: Set<String>] = [:]
        for pointer in pointers.sorted(by: { $0.createdAt > $1.createdAt }) {
            let account = pointer.pubkey.lowercased()
            guard accounts.contains(account) else { continue }
            if pointer.kind != 7, let note = embedded(inRepost: pointer.content) {
                if carried.insert(note.id).inserted { out.carried.append(note) }
                out.givers[note.id, default: []].insert(account)
            } else if let id = targetID(tags: pointer.tags) {
                if asked[account, default: []].insert(id).inserted { out.wanted[account, default: []].append(id) }
                out.givers[id, default: []].insert(account)
            }
        }
        return out
    }

    /// Whose a found note is, in `accounts` order: its writer's, and whoever
    /// reposted, liked or bookmarked it.
    static func accounts(author: String, givers: Set<String>, among accounts: [String]) -> [String] {
        let author = author.lowercased()
        return accounts.filter { $0 == author || givers.contains($0) }
    }

    /// Hidden when the account in use hides it, or every account it is from does.
    static func isHidden(accounts: [String], active: String, hides: (String) -> Bool) -> Bool {
        if hides(active) { return true }
        return !accounts.isEmpty && accounts.allSatisfy(hides)
    }

    /// What relays may be asked for: an account's likes and reposts, then its
    /// public bookmarks. Once a newer list is in (`newer`, its public entries),
    /// only that one counts: a bookmark missing from it may have been made
    /// private, and a private bookmark's id is itself private.
    static func toAsk(liked: [String], bookmarked: [BookmarkList.Entry],
                      newer: [BookmarkList.Entry]?) -> (ids: [String], articles: [BookmarkList.Entry]) {
        var ids = liked
        var articles: [BookmarkList.Entry] = []
        for entry in newer ?? bookmarked {
            if case .event(let id) = entry { ids.append(id) } else { articles.append(entry) }
        }
        return (ids, articles)
    }

    /// The newest bookmark list seen for each account (lowercased hex), from
    /// relays or from `BookmarkService`. Outlives an account switch, so a later
    /// answer with only an older list doesn't bring its entries back.
    struct NewestLists {
        private var lists: [String: (createdAt: Int64, entries: [BookmarkList.Entry])] = [:]

        mutating func keep(pubkey: String, createdAt: Int64, tags: [[String]]) {
            let account = pubkey.lowercased()
            if let held = lists[account], held.createdAt >= createdAt { return }
            lists[account] = (createdAt, BookmarkList.entries(tags))
        }

        /// The public entries of `account`'s list, when it is newer than the
        /// one made at `listAt`; nil when it isn't.
        func newer(for account: String, than listAt: Int64?) -> [BookmarkList.Entry]? {
            guard let held = lists[account], held.createdAt > (listAt ?? 0) else { return nil }
            return held.entries
        }
    }

    /// The next `size` of `waiting` that `allowed` still has; nil at the end.
    /// Taken just before each request, because a bookmark may be made private
    /// while the ones before it load.
    static func nextToAsk<T: Hashable>(_ waiting: inout ArraySlice<T>, of size: Int, allowed: Set<T>) -> [T]? {
        var out: [T] = []
        while out.count < size, let next = waiting.popFirst() {
            if allowed.contains(next) { out.append(next) }
        }
        return out.isEmpty ? nil : out
    }

    /// The ids to ask relays for: newest first, never-asked ones before those
    /// asked over `retryAfter` seconds ago, `cap` at most.
    static func toFetch(_ ids: [String], held: Set<String>, askedAt: [String: Date], now: Date,
                        retryAfter: TimeInterval = 600, cap: Int = 2000) -> [String] {
        let missing = ids.filter { !held.contains($0) }
        let fresh = missing.filter { askedAt[$0] == nil }
        let again = missing.filter { id in askedAt[id].map { now.timeIntervalSince($0) >= retryAfter } ?? false }
        return Array((fresh + again).prefix(cap))
    }

    static func chunks<T>(_ items: [T], of size: Int) -> [[T]] {
        stride(from: 0, to: items.count, by: size).map { Array(items[$0..<min($0 + size, items.count)]) }
    }
}
