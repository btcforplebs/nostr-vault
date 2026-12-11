import Foundation

/// Feeds each relay's answers into `cursors`, so every relay pages back
/// from its own oldest post (`ProfilePagingCursors`).
extension ProfileFeedLoader {
    /// The relay behind an index into `profileLinks`, as a `relayKey`.
    func cursorKey(_ relay: Int) -> String? {
        guard profileLinks.indices.contains(relay) else { return nil }
        return Self.relayKey(profileLinks[relay].url.absoluteString)
    }

    /// The opening load (on a first load) and the pages of this person's
    /// posts move the cursors; the tagged and follower pages do not.
    func movesCursors(_ subId: String) -> Bool {
        if subId.hasPrefix("profile-") { return openingFeedsCursors }
        return subId.hasPrefix("older-") && !subId.hasPrefix("older-tagged-")
    }

    func cursorReceived(relay: Int, subId: String, at createdAt: Int64) {
        guard movesCursors(subId), let key = cursorKey(relay) else { return }
        cursors.received(key, at: createdAt)
    }

    /// A relay of the opening load answered or gave up. Pages end their
    /// rounds in `finishOlderPage`.
    func openingCursorAnswered(relay: Int, finished: Bool) {
        guard openingFeedsCursors, let key = cursorKey(relay) else { return }
        cursors.answered(key, finished: finished)
        applyFloor()
    }

    /// Starts the opening load's round on a relay just asked.
    func beginOpeningCursor(relay: Int) {
        guard openingFeedsCursors, let key = cursorKey(relay) else { return }
        cursors.beginRound(key)
    }
}
