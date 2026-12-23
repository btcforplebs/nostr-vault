import Foundation

/// The people you follow come first, then everyone else.
enum HashtagSection { case follows, others }

/// What the Hashtags feed shows, as loose posts, or as conversations in the
/// threaded layout.
struct HashtagPosts<Note: ThreadGroupable> {
    var follows: [Note] = []
    var others: [Note] = []
    /// Both sections grouped in one pass. Empty in the loose layout.
    var threads: [FeedThread<Note>] = []
    /// The conversations are ranked, not sorted by latest activity.
    var isRanked = false

    var isEmpty: Bool { follows.isEmpty && others.isEmpty }

    /// A conversation belongs to the top section when anyone you follow
    /// posted in it.
    var threadsWithFollows: [FeedThread<Note>] { split.follows }
    var otherThreads: [FeedThread<Note>] { split.others }

    private var split: (follows: [FeedThread<Note>], others: [FeedThread<Note>]) {
        let ids = Set(follows.map(\.id))
        var top: [FeedThread<Note>] = [], rest: [FeedThread<Note>] = []
        for thread in threads {
            if thread.entries.contains(where: { ids.contains($0.note.id) }) { top.append(thread) } else { rest.append(thread) }
        }
        return (top, rest)
    }

    /// The older page of `section` that `new` brings goes on under its last
    /// post now; everything else in `new` waits until the list rests.
    /// False when it brings none.
    mutating func addOlder(from new: Self, to section: HashtagSection) -> Bool {
        let list: WritableKeyPath<Self, [Note]> = section == .follows ? \.follows : \.others
        let group: KeyPath<Self, [FeedThread<Note>]> = section == .follows ? \.threadsWithFollows : \.otherThreads

        // Before the posts go on: they decide which section a thread is in.
        let seenThreads = Set(threads.map(\.rootId) + threads.flatMap { $0.entries.map(\.note.id) })
        let newest = new.isRanked ? .distantFuture : self[keyPath: group].last?.latestActivity ?? .distantPast
        let olderThreads = Self.after(self[keyPath: group], in: new[keyPath: group], id: \.rootId).filter { thread in
            thread.latestActivity <= newest && !seenThreads.contains(thread.rootId) && !thread.entries.contains { seenThreads.contains($0.note.id) }
        }
        let seen = Set((follows + others).map(\.id))
        let olderPosts = Self.after(self[keyPath: list], in: new[keyPath: list], id: \.id).filter { !seen.contains($0.id) }

        guard !olderPosts.isEmpty || !olderThreads.isEmpty else { return false }
        self[keyPath: list] += olderPosts
        threads += olderThreads
        return true
    }

    /// What only goes on under everything shown, also when a new reply has
    /// moved the last one up. None when that one is gone from the new list.
    private static func after<Item>(_ shown: [Item], in list: [Item], id: KeyPath<Item, String>) -> ArraySlice<Item> {
        let ids = Set(shown.map { $0[keyPath: id] })
        guard let last = shown.last?[keyPath: id], list.contains(where: { $0[keyPath: id] == last }),
              let end = list.lastIndex(where: { ids.contains($0[keyPath: id]) }) else { return [] }
        return list[(end + 1)...]
    }
}
