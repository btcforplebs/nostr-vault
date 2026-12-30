import Foundation

/// The minimum a note has to expose to be arranged into a thread. `FeedNote`
/// conforms to it, and so does a plain fixture in the test package — the tree
/// logic is worth proving without a relay, a service or a view.
protocol ThreadGroupable {
    var id: String { get }
    var authorPubkey: String { get }
    var createdAt: Date { get }
    var parentEventId: String? { get }
    var tags: [[String]] { get }
}

/// One note placed in a thread, carrying how deep it sits under the root.
struct FeedThreadEntry<Note: ThreadGroupable>: Identifiable {
    let note: Note
    /// 0 for the root, 1 for a direct reply, and so on. Capped by
    /// `FeedThreadGrouping.maxDepth` so a long argument cannot indent the
    /// content off a phone screen.
    let depth: Int

    var id: String { note.id }
}

/// A root note plus every reply to it present in the feed, flattened into
/// reading order.
struct FeedThread<Note: ThreadGroupable>: Identifiable {
    /// The thread root's event ID, present whether or not the root itself loaded.
    let rootId: String
    /// The root note, or nil when the feed only carries replies to it and the
    /// root has not been fetched yet.
    let root: Note?
    /// Root first (when present), then replies depth-first, oldest sibling first.
    let entries: [FeedThreadEntry<Note>]
    /// Newest `createdAt` anywhere in the thread — what the feed sorts on, so a
    /// thread rises when someone replies rather than staying pinned to the
    /// root's age.
    let latestActivity: Date
    /// The entries behind the card's "Thread contains muted words" row
    /// (`MutedThreadFold`).
    var foldedIds: Set<String> = []

    var id: String { rootId }

    /// Everything below the root, in the same order as `entries`.
    var replies: [FeedThreadEntry<Note>] {
        guard let root else { return entries }
        return entries.filter { $0.note.id != root.id }
    }

    /// The `limit` most recent replies, plus the replies they answer, kept in
    /// reading order. A reply is what lifts a thread to the top of the feed,
    /// so a folded card has to show the replies that did it rather than the
    /// oldest few; and a reply shown without the one it answers reads as an
    /// answer to the root (Logen 12-14, "so jack is a cat?" under the wrong
    /// branch), so each one's parent chain up to the root stays visible.
    /// `keptIds` stay too, whatever their age, with their own parents.
    func latestReplies(limit: Int, keeping keptIds: Set<String> = []) -> [FeedThreadEntry<Note>] {
        let all = replies
        guard all.count > limit else { return all }
        let newest = all.enumerated()
            .sorted { lhs, rhs in
                lhs.element.note.createdAt == rhs.element.note.createdAt
                    ? lhs.offset > rhs.offset
                    : lhs.element.note.createdAt > rhs.element.note.createdAt
            }
            .prefix(limit)
            .map(\.element.note)
        var byId: [String: Note] = [:]
        for entry in all { byId[entry.note.id] = entry.note }
        var shown = Set<String>()
        for note in newest + all.map(\.note).filter({ keptIds.contains($0.id) }) {
            var current: Note? = note
            // Stops at the root (not a reply), at a parent the card does not
            // hold, and at a note already kept (which covers a cycle).
            while let n = current, shown.insert(n.id).inserted {
                current = n.parentEventId.flatMap { byId[$0] }
            }
        }
        return all.filter { shown.contains($0.id) }
    }

    /// The notes replies here answer that the thread does not hold, other
    /// than the root: the card fetches them so each reply can sit under its
    /// parent instead of under the root.
    var missingParentIds: [String] {
        let held = Set(entries.map(\.note.id))
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let parentId = entry.note.parentEventId, parentId != rootId,
                  !held.contains(parentId), seen.insert(parentId).inserted else { return nil }
            return parentId
        }
    }

    /// Distinct authors, root first, in the order they appear in the thread.
    var participantPubkeys: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in entries where seen.insert(entry.note.authorPubkey).inserted {
            result.append(entry.note.authorPubkey)
        }
        return result
    }
}

enum FeedThreadGrouping {
    /// Indentation stops here; deeper replies keep their order but share the
    /// last rail, which is what every readable mobile thread does.
    static let maxDepth = 4

    /// Arrange a flat, newest-first feed into threads.
    ///
    /// - Parameters:
    ///   - notes: the feed as rendered today, in feed order.
    ///   - resolveNote: looks up a note that is referenced but not in `notes`
    ///     (an ancestor the feed never showed). Returning nil is fine — the
    ///     thread is then rooted at the highest ancestor that did load.
    ///   - keepFeedOrder: keep threads in the order their roots first appear
    ///     in `notes` instead of by latest activity. Popular is ranked by
    ///     score and Global by time, and a reply fetched after the posts
    ///     must not reshuffle either list.
    ///   - isWordMuted: whether a muted word hides the note. It stays in its
    ///     thread, folded with every answer under it, and doesn't lift it.
    /// - Returns: threads ordered by `latestActivity`, newest first, unless
    ///   `keepFeedOrder` is set.
    static func build<Note: ThreadGroupable>(
        notes: [Note],
        keepFeedOrder: Bool = false,
        isWordMuted: (Note) -> Bool = { _ in false },
        resolveNote: (String) -> Note? = { _ in nil }
    ) -> [FeedThread<Note>] {
        guard !notes.isEmpty else { return [] }

        // Everything we can see: the feed plus any ancestor we can resolve.
        var pool: [String: Note] = [:]
        for note in notes { pool[note.id] = note }

        for note in notes {
            var currentId = note.parentEventId
            var hops = 0
            while let id = currentId, pool[id] == nil, hops < 64 {
                guard let resolved = resolveNote(id) else { break }
                pool[id] = resolved
                currentId = resolved.parentEventId
                hops += 1
            }
        }

        // Resolve each feed note to the topmost ancestor we actually have.
        var rootIdCache: [String: String] = [:]
        func rootId(for note: Note) -> String {
            if let cached = rootIdCache[note.id] { return cached }

            var chain: [String] = []
            var current = note
            var hops = 0
            while let parentId = current.parentEventId, hops < 64 {
                chain.append(current.id)
                guard let parent = pool[parentId] else {
                    // The parent never loaded. NIP-10 may still name the real
                    // root, which keeps sibling branches of one conversation
                    // together instead of scattering them.
                    let resolved = taggedRootId(of: current) ?? parentId
                    for id in chain { rootIdCache[id] = resolved }
                    rootIdCache[note.id] = resolved
                    return resolved
                }
                current = parent
                hops += 1
            }

            let resolved = current.id
            for id in chain { rootIdCache[id] = resolved }
            rootIdCache[note.id] = resolved
            return resolved
        }

        // Group, preserving the order roots first appear in the feed so a
        // stable tie-break exists for threads sharing a timestamp.
        var order: [String] = []
        var grouped: [String: [Note]] = [:]
        var seenInGroup: [String: Set<String>] = [:]

        func add(_ note: Note, to root: String) {
            if seenInGroup[root]?.contains(note.id) == true { return }
            if grouped[root] == nil {
                grouped[root] = []
                seenInGroup[root] = []
                order.append(root)
            }
            grouped[root]?.append(note)
            seenInGroup[root]?.insert(note.id)
        }

        for note in notes {
            let root = rootId(for: note)
            add(note, to: root)

            // Pull in resolved ancestors between this note and the root so the
            // thread reads as a chain rather than jumping over missing links.
            var currentId = note.parentEventId
            var hops = 0
            while let id = currentId, let ancestor = pool[id], hops < 64 {
                add(ancestor, to: root)
                currentId = ancestor.parentEventId
                hops += 1
            }

            // A root taken from the NIP-10 tag (the reply's parent never
            // loaded) is no ancestor of anything in the pool, so the walk above
            // never adds it, and the card kept saying "Loading the start of
            // this thread…" with the root already fetched.
            if pool[root] == nil, let resolved = resolveNote(root) { pool[root] = resolved }
            if let rootNote = pool[root] { add(rootNote, to: root) }
        }

        var threads: [FeedThread<Note>] = []
        for root in order {
            guard let members = grouped[root] else { continue }
            let rootNote = members.first(where: { $0.id == root })
            let entries = flatten(members: members, rootId: root)
            let folded = MutedThreadFold.foldedIds(inThread: members, root: rootNote, isMuted: isWordMuted)
            let latest = members.filter { !folded.contains($0.id) }.map(\.createdAt).max()
                ?? members.map(\.createdAt).max() ?? Date.distantPast
            threads.append(
                FeedThread(rootId: root, root: rootNote, entries: entries, latestActivity: latest, foldedIds: folded)
            )
        }

        if keepFeedOrder { return threads }
        return threads.sorted { lhs, rhs in
            if lhs.latestActivity == rhs.latestActivity {
                return (order.firstIndex(of: lhs.rootId) ?? 0) < (order.firstIndex(of: rhs.rootId) ?? 0)
            }
            return lhs.latestActivity > rhs.latestActivity
        }
    }

    /// The feed's grouping as the feed view shows it: `build`, with a blocked
    /// author's post never pulled in as context and a conversation a blocked
    /// author started left out. A post the mute list hides (`hides`: a muted
    /// hashtag or thread) is treated the same way: the filter only
    /// hides it from the list, it is still in the caches `find` reads, and
    /// the thread builder brought it back as a reply's root in full
    /// (Logen 12-07, "scruples"). One hidden by a muted word alone
    /// (`isWordMuted`) stays, folded (`MutedThreadFold`). Pure, so it can run off the main thread:
    /// `find` stands in for `FeedService.findNote`.
    static func groupFeed<Note: ThreadGroupable>(
        notes: [Note],
        keepFeedOrder: Bool,
        blocked: Set<String>,
        hides: (Note) -> Bool = { _ in false },
        isWordMuted: (Note) -> Bool = { _ in false },
        find: (String) -> Note?
    ) -> [FeedThread<Note>] {
        func withheld(_ note: Note) -> Bool { blocked.contains(note.authorPubkey) || hides(note) }
        // Replies fetched for a thread (Global, the local DVM feeds) skip the
        // feed filter, so a muted one is taken out here too.
        return build(notes: notes.filter { !hides($0) }, keepFeedOrder: keepFeedOrder, isWordMuted: isWordMuted) { id in
            // Ancestors the timeline never showed still live in the feed
            // service's caches; pulling them in keeps a conversation whole.
            // A blocked author's or muted post is never pulled in as context.
            guard let note = find(id), !withheld(note) else { return nil }
            return note
        }.filter { thread in
            // A conversation started by a blocked author or a muted post
            // goes entirely. Its root is withheld above, so without this the
            // card would sit on "Loading the start of this thread…" forever.
            guard thread.root == nil, let root = find(thread.rootId) else { return true }
            return !withheld(root)
        }
    }

    /// Order threads by the sort key each had when it was first shown, so a
    /// reply (yours or anyone's) fills its card in place instead of lifting
    /// it to the top under the reader. A thread with no key yet sorts by its
    /// own latest activity: a newly active conversation goes above, an older
    /// page goes below. Clearing `frozenKeys` is a full re-sort.
    ///
    /// - Returns: the ordered threads and the keys to keep for the next build
    ///   (only threads still shown, so the map can't outgrow the feed).
    static func applyFrozenOrder<Note: ThreadGroupable>(
        _ threads: [FeedThread<Note>],
        frozenKeys: [String: Date]
    ) -> (threads: [FeedThread<Note>], keys: [String: Date]) {
        var keys: [String: Date] = [:]
        keys.reserveCapacity(threads.count)
        for thread in threads {
            keys[thread.rootId] = frozenKeys[thread.rootId] ?? thread.latestActivity
        }
        let ordered = threads.enumerated().sorted { lhs, rhs in
            let l = keys[lhs.element.rootId] ?? .distantPast
            let r = keys[rhs.element.rootId] ?? .distantPast
            return l != r ? l > r : lhs.offset < rhs.offset
        }.map(\.element)
        return (ordered, keys)
    }

    /// Whether the threaded feed keeps the flat feed's own order instead of
    /// sorting threads by their latest activity. Global and the local DVM
    /// feeds always do (their replies are fetched after the posts). With
    /// Show replies off it is plain chronological by each post's own time,
    /// as the flat feed is: a reply the reader asked not to see must not
    /// lift its parent above newer posts (Logen 12-10).
    static func keepsFeedOrder(fetchesReplies: Bool, showReplies: Bool) -> Bool {
        fetchesReplies || !showReplies
    }

    /// The threads to show and the frozen sort keys to keep. A feed in its
    /// own order, or one still loading, is shown as built and drops its
    /// keys: keys frozen while replies were on hold reply times, and kept
    /// they would go on lifting parents after Replies is switched off.
    /// Otherwise the activity order is frozen (`applyFrozenOrder`).
    static func placeThreads<Note: ThreadGroupable>(
        _ built: [FeedThread<Note>],
        frozenKeys: [String: Date],
        keepsFeedOrder: Bool,
        isLoading: Bool
    ) -> (threads: [FeedThread<Note>], keys: [String: Date]) {
        if keepsFeedOrder || isLoading { return (built, [:]) }
        return applyFrozenOrder(built, frozenKeys: frozenKeys)
    }

    /// Depth-first walk from the root, oldest sibling first, so a thread reads
    /// top to bottom the way it was written.
    private static func flatten<Note: ThreadGroupable>(members: [Note], rootId: String) -> [FeedThreadEntry<Note>] {
        var byId: [String: Note] = [:]
        for note in members { byId[note.id] = note }

        var children: [String: [Note]] = [:]
        var tops: [Note] = []
        let hasRoot = byId[rootId] != nil
        for note in members where note.id != rootId {
            // A note whose parent is missing from this group still belongs to the
            // thread; hang it off the root rather than dropping it, in time order
            // among the root's own replies. Drawn after all of them, it sat
            // below a later branch as if it answered that one (Logen 12-14).
            if let parentId = note.parentEventId, byId[parentId] != nil, parentId != note.id {
                children[parentId, default: []].append(note)
            } else if hasRoot {
                children[rootId, default: []].append(note)
            } else {
                tops.append(note)
            }
        }
        for key in children.keys {
            children[key]?.sort { $0.createdAt < $1.createdAt }
        }
        tops.sort { $0.createdAt < $1.createdAt }

        var entries: [FeedThreadEntry<Note>] = []
        var visited = Set<String>()

        func visit(_ note: Note, depth: Int) {
            guard visited.insert(note.id).inserted else { return }
            entries.append(FeedThreadEntry(note: note, depth: min(depth, maxDepth)))
            for child in children[note.id] ?? [] {
                visit(child, depth: depth + 1)
            }
        }

        if let root = byId[rootId] {
            visit(root, depth: 0)
        } else {
            // Root never loaded: its direct replies become the top level.
            for top in tops { visit(top, depth: 1) }
        }

        return entries
    }

    /// The `root`-marked e-tag from NIP-10, when the author wrote one.
    private static func taggedRootId<Note: ThreadGroupable>(of note: Note) -> String? {
        note.tags.first { $0.count >= 4 && $0[0] == "e" && $0[3] == "root" }?[1]
    }

    /// The replies under one note, as condensed lines in reading order: each
    /// reply followed by its own replies, oldest first at every level. Depth
    /// starts at 1 for a direct reply and is capped at `maxDepth`. A note
    /// seen twice (a reply cycle, or a duplicate in the pool) is drawn once.
    static func replyTree<Note: ThreadGroupable>(under parentId: String, in pool: [Note]) -> [FeedThreadEntry<Note>] {
        var children: [String: [Note]] = [:]
        for note in pool {
            if let parent = note.parentEventId { children[parent, default: []].append(note) }
        }
        var out: [FeedThreadEntry<Note>] = []
        var seen: Set<String> = [parentId]
        func visit(_ id: String, depth: Int) {
            for child in (children[id] ?? []).sorted(by: { $0.createdAt < $1.createdAt }) {
                guard seen.insert(child.id).inserted else { continue }
                out.append(FeedThreadEntry(note: child, depth: min(depth, maxDepth)))
                visit(child.id, depth: depth + 1)
            }
        }
        visit(parentId, depth: 1)
        return out
    }
}

// MARK: - Thread view reply visibility

/// Which replies a thread view shows.
enum ThreadReplyVisibility {
    /// Every reply under `rootId`, at any depth, except the ones `isHidden`
    /// drops (blocked people, spam). The thread view folds replies from
    /// outside your web with `split`.
    static func shown<T>(under rootId: String, in notes: [T],
                         id: (T) -> String, parentId: (T) -> String?,
                         isHidden: (T) -> Bool) -> [T] {
        descendants(of: rootId, in: notes, id: id, parentId: parentId).filter { !isHidden($0) }
    }

    /// `shown`, with replies from outside your web (`isOutside`) folded
    /// away: each such reply goes into `outside` together with everything
    /// under it, so the thread never shows an answer to a reply it hides
    /// (the author talking to nobody). `outside` keeps the tree order.
    static func split<T>(under rootId: String, in notes: [T],
                         id: (T) -> String, parentId: (T) -> String?,
                         isHidden: (T) -> Bool, isOutside: (T) -> Bool) -> (inside: [T], outside: [T]) {
        var children: [String: [T]] = [:]
        for n in notes { if let p = parentId(n) { children[p, default: []].append(n) } }
        var inside: [T] = [], outside: [T] = []
        var queue: [(String, Bool)] = [(rootId, false)]
        var seen: Set<String> = [rootId]
        while let (next, folded) = queue.popLast() {
            for child in children[next] ?? [] where seen.insert(id(child)).inserted {
                let childFolded = folded || isOutside(child)
                if !isHidden(child) {
                    if childFolded { outside.append(child) } else { inside.append(child) }
                }
                queue.append((id(child), childFolded))
            }
        }
        return (inside, outside)
    }

    /// Every note under `rootId`, at any depth, among `notes`.
    static func descendants<T>(of rootId: String, in notes: [T],
                               id: (T) -> String, parentId: (T) -> String?) -> [T] {
        var children: [String: [T]] = [:]
        for n in notes { if let p = parentId(n) { children[p, default: []].append(n) } }
        var result: [T] = []
        var queue = [rootId]
        var seen: Set<String> = [rootId]
        while let next = queue.popLast() {
            for child in children[next] ?? [] where seen.insert(id(child)).inserted {
                result.append(child)
                queue.append(id(child))
            }
        }
        return result
    }
}
