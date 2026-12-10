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
/// returns to the row that was tapped.
enum ByPersonScroll: Equatable {
    case top
    case row(String)

    static func anchorId(for pubkey: String) -> String { "byPerson.row." + pubkey }

    static func target(from old: String?, to new: String?) -> ByPersonScroll {
        if new == nil, let old { return .row(old) }
        return .top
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
