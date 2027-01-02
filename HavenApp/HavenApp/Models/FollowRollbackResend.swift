import Foundation

/// Whether a failed follow edit's rollback must send a relay's live feed REQ
/// again. A failed follow doesn't: its tap only added someone, so the REQ
/// still asks for everyone the rollback puts back, and a re-send just
/// reloaded the feed a second time (user report, 3.5.4, 2027-01-02). A
/// failed unfollow does when the relay's last REQ was built after the tap,
/// without that person: it reconnected while the save waited, or a later
/// tap re-sent the REQ (Tod, #4557). Twin of Android `FollowRollbackResend`.
enum FollowRollbackResend {
    /// True when the relay's last primary REQ (`sent`) would miss someone in
    /// `desired`, the authors it should ask for once the list is put back,
    /// or its distant authors changed. No REQ recorded for a relay that is
    /// connected means none is live there (the send was skipped while the
    /// follow set was empty), so it is sent when there is anyone to ask for.
    static func needed(desired: [String], desiredDistant: [String], sent: FeedSubscriptionLedger.Entry?) -> Bool {
        guard let sent else { return !desired.isEmpty }
        return !Set(sent.authors).isSuperset(of: desired) || sent.distant != desiredDistant
    }
}
