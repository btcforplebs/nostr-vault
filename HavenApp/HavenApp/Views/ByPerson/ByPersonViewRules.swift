import Foundation

/// Rules for how the By person view behaves on screen (Tron's Apple bug
/// review, 2026-12-09). Pure, so MediaLogicTests can check them.

/// Rows are rebuilt only when what they are made from changes: the feed's
/// note ids, the people you follow, the account and the last-seen map. A
/// profile batch or any other publish from the services redraws the list
/// but reuses the rows.
final class ByPersonRowsMemo {
    struct Key: Equatable {
        let noteIds: [String]
        let follows: [String]
        let me: String
        let lastSeen: [String: Int64]
    }

    private var key: Key?
    private var cached: [ByPersonRow] = []
    private(set) var builds = 0

    func rows(notes: [FeedNote], follows: [String], me: String,
              lastSeen: [String: Int64]) -> [ByPersonRow] {
        let next = Key(noteIds: notes.map(\.id), follows: follows, me: me, lastSeen: lastSeen)
        if next == key { return cached }
        key = next
        builds += 1
        cached = ByPersonFeed.rows(notes: notes, follows: Set(follows), me: me, lastSeen: lastSeen)
        return cached
    }
}

/// Where the feed scrolls when the person open changes. Opening a person
/// starts at the top of their notes, where the back button is; going Back
/// returns to the row that was tapped, where it was on screen.
enum ByPersonScroll: Equatable {
    case top
    /// The row's unit point lined up with the same point of the scroll
    /// view (`ScrollViewProxy.scrollTo` anchor); 0.5 centres it.
    case row(String, anchorY: Double = 0.5)

    static func anchorId(for pubkey: String) -> String { "byPerson.row." + pubkey }

    /// `anchorY`: where the person's row sat when it was tapped (`anchorY(rowTop:…)`).
    static func target(from old: String?, to new: String?, anchorY: Double? = nil) -> ByPersonScroll {
        if new == nil, let old { return .row(old, anchorY: anchorY ?? 0.5) }
        return .top
    }

    /// The scroll anchor that puts a row's top back at `rowTop` (points
    /// below the scroll view's top): scrollTo lines up the row's point y
    /// with the view's point y, so the row top lands at y * (viewport - row).
    static func anchorY(rowTop: Double, rowHeight: Double, viewport: Double) -> Double {
        let room = viewport - rowHeight
        guard room > 0 else { return 0.5 }
        return min(1, max(0, rowTop / room))
    }
}

/// Swiping back from a person's notes (`ByPersonSwipeBack`): letting go
/// goes Back past a third of the width, or on a flick to the right; a
/// flick back to the left always cancels.
enum ByPersonSwipeRule {
    static func goesBack(dx: Double, velocity: Double, width: Double) -> Bool {
        guard width > 0, dx > 0, velocity > -200 else { return false }
        return dx > width / 3 || (velocity > 500 && dx > 20)
    }
}

/// Notes count as seen only while the person's notes are on screen, not
/// while a note pushed on top of them covers the view.
enum ByPersonSeenGate {
    static func marksSeen(personOpen: Bool, onScreen: Bool) -> Bool {
        personOpen && onScreen
    }
}

/// Threaded view: a person's notes are shown in the same conversation cards
/// Following draws, not regrouped. These are Following's own threads, in
/// Following's order, kept when they hold one of the person's notes (by id,
/// so reposts stay out exactly as in `ByPersonFeed.notes(of:in:)`).
enum ByPersonThreads {
    static func threads<Note: ThreadGroupable>(holding noteIds: Set<String>,
                                               in threads: [FeedThread<Note>]) -> [FeedThread<Note>] {
        guard !noteIds.isEmpty else { return [] }
        return threads.filter { thread in thread.entries.contains { noteIds.contains($0.note.id) } }
    }
}
