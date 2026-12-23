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
}
