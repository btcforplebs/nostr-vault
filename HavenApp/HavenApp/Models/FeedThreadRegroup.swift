import Foundation

/// Grouping the threaded feed off the main thread.
enum FeedThreadRegroup {
    /// Runs `group` on a background task, then `apply` on the main actor only
    /// if `isCurrent()` still holds, so a grouping a newer one overtook is
    /// dropped rather than applied over it.
    @discardableResult
    static func offMain<T>(_ group: @escaping () -> T,
                           isCurrent: @escaping @MainActor () -> Bool,
                           apply: @escaping @MainActor (T) -> Void) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) {
            let built = group()
            await MainActor.run {
                guard isCurrent() else { return }
                apply(built)
            }
        }
    }

    /// Whether a finished grouping is shown. The current one always is. While
    /// the feed shows nothing, any newer one is too: notes streaming in faster
    /// than one grouping takes would otherwise overtake every result, and the
    /// feed would stay blank for the whole fill. `floor` is the first
    /// generation of the feed on screen, so a grouping of the feed just left
    /// never lands on the new one. A result older than one already shown is
    /// dropped.
    static func shouldApply(generation: Int, current: Int, floor: Int,
                            lastApplied: Int, showingNothing: Bool) -> Bool {
        guard generation >= floor, generation > lastApplied else { return false }
        return generation == current || showingNothing
    }

    /// The threads of a new grouping that only go on under the ones shown:
    /// after every one of them, also when a new reply has moved the last one
    /// shown further up, and holding no note that is already on screen
    /// in another card. None when the last one shown is gone from it. Sorted
    /// by activity (not `keepsFeedOrder`), also none newer than the last one:
    /// with a reply in every card shown, a new one can come right after them.
    static func older<Note: ThreadGroupable>(in placed: [FeedThread<Note>], than shown: [FeedThread<Note>],
                                             keepsFeedOrder: Bool) -> [FeedThread<Note>] {
        var seen = Set(shown.map(\.rootId))
        guard let last = shown.last, placed.contains(where: { $0.rootId == last.rootId }),
              let end = placed.lastIndex(where: { seen.contains($0.rootId) }) else { return [] }
        for thread in shown { seen.formUnion(thread.entries.map(\.note.id)) }
        return placed[(end + 1)...].filter { thread in
            (keepsFeedOrder || thread.latestActivity <= last.latestActivity) &&
                !seen.contains(thread.rootId) && !thread.entries.contains { seen.contains($0.note.id) }
        }
    }

    /// A regroup while a post is open in place: its card and every card above
    /// it stay exactly as shown, so the open post can't move, not for a frame.
    /// Under them goes what the new grouping has there, and what was shown
    /// there before. `waits`: something above changed and was left out; it
    /// lands when the post closes, as Auto-load's posts do. Nil when the open
    /// post's card is in neither list: there is nothing to keep.
    static func underOpenPost<Note: ThreadGroupable>(
        _ placed: [FeedThread<Note>], shown: [FeedThread<Note>], openNoteId: String
    ) -> (threads: [FeedThread<Note>], waits: Bool)? {
        guard let at = shown.firstIndex(where: { $0.entries.contains { $0.note.id == openNoteId } }),
              let from = placed.firstIndex(where: { $0.rootId == shown[at].rootId }) else { return nil }
        let kept = shown[...at]
        var seen = Set(kept.map(\.rootId))
        for thread in kept { seen.formUnion(thread.entries.map(\.note.id)) }
        let wasUnder = Set(shown[(at + 1)...].map(\.rootId))
        let under = placed.enumerated().filter { index, thread in
            (index > from || wasUnder.contains(thread.rootId)) &&
                !seen.contains(thread.rootId) && !thread.entries.contains { seen.contains($0.note.id) }
        }.map(\.element)
        let same = kept.count + under.count == placed.count && kept.elementsEqual(placed[...from]) { was, now in
            was.rootId == now.rootId && (was.root == nil) == (now.root == nil) &&
                was.entries.elementsEqual(now.entries) { $0.note.id == $1.note.id && $0.depth == $1.depth }
        }
        return (kept + under, !same)
    }
}
