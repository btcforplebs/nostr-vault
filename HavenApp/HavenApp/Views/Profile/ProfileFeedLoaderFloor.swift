import Foundation

/// What `ProfileFeedLoader.applyFloor` does to the lists when the floor
/// moves. Kept apart from the loader so the tests can run it.
///
/// The floor only ever holds back posts that are still coming in. A slow
/// relay that answers late with a newer cursor raises the floor; pulling
/// posts already on screen back into the held list made the list shrink
/// until the other relays paged down again (Tron, #3497). So posts on the
/// page stay, and only waiting posts the floor has passed come on.
enum ProfileFloorMove {
    /// The new lists, or nil when nothing moves.
    static func apply<T>(shown: [T], held: [T], cursors: ProfilePagingCursors,
                         createdAt: (T) -> Int64,
                         by order: (T, T) -> Bool) -> (shown: [T], held: [T])? {
        let waiting = cursors.split(held, createdAt: createdAt)
        guard !waiting.shown.isEmpty else { return nil }
        return ((shown + waiting.shown).sorted(by: order), waiting.held)
    }
}
