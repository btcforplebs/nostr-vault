import Foundation

/// Where the follow list page puts each row, held while the page is open: a
/// follow, unfollow or rollback changes only the row's button, and the row
/// moves to its new group the next time the page opens.
///
/// Before, every tap re-grouped the rows at once (a new follow jumped up into
/// "Follows", a failed one dropped back, an unfollow on your own Following
/// tab took the row away), so the rows under the thumb moved and the next
/// tap hit someone else's "Following" button, which unfollows in one tap
/// (user report, 3.5.4, 2027-01-02: 20 follows gone while following people
/// back). Twin of Android `FollowListPlacement` (#4557).
///
/// Until the account's follow list is known, rows follow it live: that is
/// the list loading, not a tap. One instance per page (FollowListFollowWatch).
final class FollowListPlacement {
    private var held: Set<String>?
    private var heldRows: [String]?

    /// The follows the rows are grouped by: `followed` as it was when the
    /// list became `known`, kept from then on.
    func groups(_ followed: [String], known: Bool) -> Set<String> {
        if let held { return held }
        let now = Set(followed)
        if known { held = now }
        return now
    }

    /// Your own Following tab's rows: `following` as it was when the list
    /// became `known`. A row unfollowed since stays (its button says
    /// Follow); someone followed since, in another app, goes at the end.
    func rows(_ following: [String], known: Bool) -> [String] {
        guard let kept = heldRows else {
            if known { heldRows = following }
            return following
        }
        let have = Set(kept)
        let added = following.filter { !have.contains($0) }
        guard !added.isEmpty else { return kept }
        let out = kept + added
        heldRows = out
        return out
    }
}
