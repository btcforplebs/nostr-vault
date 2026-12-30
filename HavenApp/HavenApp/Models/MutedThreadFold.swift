import Foundation

/// One "Thread contains muted words" row per thread, in place of a "Hidden:
/// muted word" row per post (Logen 2026-12-30). A post hidden by a muted word
/// takes every answer under it along; when it is the thread's first post,
/// that is the whole thread. Web and Android twins follow the same rule.
///
/// Only muted words fold. A muted person's posts were taken out before this
/// runs and are in no fold, so opening one can't bring them back.
enum MutedThreadFold {
    static let label = "Thread contains muted words"

    /// Of `notes`, the ones hidden by a muted word (`isMuted`) and every
    /// answer under them.
    static func foldedIds<Note: ThreadGroupable>(_ notes: [Note], isMuted: (Note) -> Bool) -> Set<String> {
        let muted = notes.filter(isMuted)
        guard !muted.isEmpty else { return [] }
        var children: [String: [String]] = [:]
        for note in notes { if let parent = note.parentEventId { children[parent, default: []].append(note.id) } }
        var folded = Set<String>()
        var queue = muted.map(\.id)
        while let id = queue.popLast() {
            guard folded.insert(id).inserted else { continue }
            queue += children[id] ?? []
        }
        return folded
    }

    /// What a feed thread folds. A hidden first post takes everything with it,
    /// a reply whose parent isn't in the thread included.
    static func foldedIds<Note: ThreadGroupable>(inThread notes: [Note], root: Note?, isMuted: (Note) -> Bool) -> Set<String> {
        if let root, isMuted(root) { return Set(notes.map(\.id)) }
        return foldedIds(notes, isMuted: isMuted)
    }

    /// The replies a thread page draws: `pool` with everything folded taken
    /// out but the first hidden reply in reading order, whose place the row
    /// takes (`rowId`).
    static func replies<Note: ThreadGroupable>(in pool: [Note], under parentId: String,
                                               muted: Set<String>) -> (pool: [Note], rowId: String?) {
        guard !muted.isEmpty else { return (pool, nil) }
        let folded = foldedIds(pool) { muted.contains($0.id) }
        let rowId = FeedThreadGrouping.replyTree(under: parentId, in: pool).first { folded.contains($0.id) }?.id
        return (pool.filter { !folded.contains($0.id) || $0.id == rowId }, rowId)
    }

    /// The conversation from its first post down to the one being read: the
    /// part above the first post a muted word hides, and whether anything is
    /// hidden, the post being read included. `root` counts even when a post
    /// between it and the others never loaded.
    static func above<Note: ThreadGroupable>(_ chain: [Note], root: Note?,
                                             isMuted: (Note) -> Bool) -> (shown: [Note], isFolded: Bool) {
        if let root, isMuted(root) { return ([], true) }
        guard let first = chain.firstIndex(where: isMuted) else { return (chain, false) }
        return (Array(chain[..<first]), true)
    }

    // MARK: - One post per row

    /// The flat feed's folds: which posts belong to one, and the post whose
    /// place the thread's row takes.
    struct Flat: Equatable {
        /// Post id to its thread's first post id.
        var threads: [String: String] = [:]
        var rows: Set<String> = []

        /// Whether the list leaves the post out while its thread is folded.
        func leavesOut(_ id: String, isRevealed: (String) -> Bool) -> Bool {
            guard let thread = threads[id], !rows.contains(id) else { return false }
            return !isRevealed(thread)
        }
    }

    /// Folds a feed that lists posts one by one. A post is folded when it, or
    /// a post above it that `find` knows, is hidden by a muted word. The row
    /// goes where the thread's first folded post is in the list. A hidden
    /// post alone in the feed is no thread: it keeps its own row.
    static func flat(_ notes: [FeedNote], isMuted: (FeedNote) -> Bool, find: (String) -> FeedNote?) -> Flat {
        var verdicts: [String: Bool] = [:]
        func hidden(_ note: FeedNote) -> Bool {
            if let known = verdicts[note.id] { return known }
            let verdict = isMuted(note)
            verdicts[note.id] = verdict
            return verdict
        }
        var order: [String] = []
        var members: [String: [FeedNote]] = [:]
        for note in notes {
            var folded = hidden(note)
            var top = note
            var seen: Set<String> = [note.id]
            while let id = top.parentEventId, seen.count < 64, seen.insert(id).inserted, let parent = find(id) {
                folded = folded || hidden(parent)
                top = parent
            }
            let tagged = note.parentEventId == nil ? nil : NIP10Thread.rootEventId(kind: note.kind, tags: note.tags)
            if !folded, let tagged, let root = find(tagged) { folded = hidden(root) }
            guard folded else { continue }
            let thread = tagged ?? top.id
            if members[thread] == nil { order.append(thread) }
            members[thread, default: []].append(note)
        }
        var flat = Flat()
        for thread in order {
            guard let posts = members[thread], let first = posts.first,
                  posts.count > 1 || !hidden(first) else { continue }
            for post in posts { flat.threads[post.id] = thread }
            flat.rows.insert(first.id)
        }
        return flat
    }
}

extension FeedThread {
    /// Nothing of the thread is left to read: its card is the row alone.
    var isAllFolded: Bool { !foldedIds.isEmpty && entries.allSatisfy { foldedIds.contains($0.id) } }

    /// A hidden post with no thread around it: it keeps "Hidden: muted word".
    var isOneHiddenPost: Bool { entries.count == 1 && isAllFolded }

    /// The thread as its card draws it folded, and the entry whose place the
    /// row takes: the first hidden reply.
    var folded: (thread: FeedThread, rowId: String?) {
        guard let rowId = entries.first(where: { foldedIds.contains($0.id) })?.id else { return (self, nil) }
        return (FeedThread(rootId: rootId, root: root,
                           entries: entries.filter { !foldedIds.contains($0.id) || $0.id == rowId },
                           latestActivity: latestActivity), rowId)
    }
}
