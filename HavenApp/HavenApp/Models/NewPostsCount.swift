import Foundation

/// The number on the feed's New Posts pill (Logen 2026-12-29): how many new
/// posts or cards a tap adds to the feed and view being read. Not the length
/// of the waiting list: that also holds posts this feed or view hides, and
/// posts whose card is up already.
enum NewPostsCount {
    /// How the feed is drawn now.
    enum View {
        case flat
        /// `cards`: every post the thread cards on screen hold or stand for.
        case threaded(cards: Set<String>)
        /// The people list (`open` nil) or one person's posts. `cards` is
        /// that person's thread cards, empty in the flat layout.
        case byPerson(open: String?, follows: Set<String>, me: String, cards: Set<String>)
    }

    /// Of the waiting posts, the ones the open feed would gain.
    ///
    /// - Parameters:
    ///   - pending: every waiting post.
    ///   - visible: the ones that pass this feed's filter.
    ///   - shown: the feed as it is now.
    ///   - isHeld: a post the feed's list has already. It came in another way
    ///     while its copy waited, and a tap skips the copy.
    ///   - wordMuted: of the posts given, those that would only add a
    ///     "Hidden: muted word" row.
    ///   - wholeFeed: the feed's filter over its own posts and the waiting
    ///     ones together, for Discover: its distant connections are rationed
    ///     over the whole list, not over the waiting ones alone.
    static func waiting(pending: [FeedNote], visible: [FeedNote], mode: FeedMode, shown: [FeedNote],
                        isHeld: (String) -> Bool, wordMuted: ([FeedNote]) -> Set<String>,
                        wholeFeed: () -> [FeedNote]) -> [FeedNote] {
        var fresh = visible.filter { !isHeld($0.id) }
        guard !fresh.isEmpty else { return [] }
        if mode == .discovery {
            let ids = Set(pending.map(\.id))
            fresh = wholeFeed().filter { ids.contains($0.id) && !isHeld($0.id) }
        }
        let muted = wordMuted(fresh)
        fresh.removeAll { muted.contains($0.id) }
        if mode == .articles {
            // An edited article takes its older version's place.
            let addresses = Set(shown.map(address))
            fresh.removeAll { addresses.contains(address($0)) }
        }
        return fresh
    }

    /// How many of `waiting` the open view would gain.
    static func count(_ waiting: [FeedNote], in view: View) -> Int {
        switch view {
        case .flat:
            return waiting.count
        case .threaded(let cards):
            // A waiting post is never a reply, so it heads its own card. That
            // card is up already when a reply to the post came first.
            return waiting.filter { !cards.contains($0.id) }.count
        case .byPerson(let open, let follows, let me, let cards):
            return waiting.filter { note in
                let owner = ByPersonFeed.owner(of: note)
                guard owner != me, follows.contains(owner) else { return false }
                return open.map { $0 == owner && !cards.contains(note.id) } ?? true
            }.count
        }
    }

    /// Every post `threads` hold, and each card's root even before it loads.
    static func cardIds<Note: ThreadGroupable>(_ threads: [FeedThread<Note>]) -> Set<String> {
        var ids = Set<String>()
        for thread in threads {
            ids.insert(thread.rootId)
            for entry in thread.entries { ids.insert(entry.note.id) }
        }
        return ids
    }

    /// `pubkey:d`, as `FeedFilterEngine.dedupeAddressable` tells articles apart.
    private static func address(_ note: FeedNote) -> String {
        let dTag = note.tags.first { $0.count >= 2 && $0[0] == "d" }?[1]
        return "\(note.pubkey):\(dTag ?? note.id)"
    }
}
