import Foundation

/// The red dots for messages (Logen 2026-12-06).
///
/// Pure Foundation so MediaLogicTests can compile and test it directly.
enum MessagesDot {
    /// The Messages tab (dock, iPad rail, Mac rail): an unread DM or any
    /// group with something unread. Stranger Requests stay out, as in
    /// `DMService.totalUnreadCount`.
    static func isShown(dmUnread: Int, groupUnread: Bool) -> Bool {
        dmUnread > 0 || groupUnread
    }

    /// The account picture the iPhone dock folds into: Vault news or
    /// unread messages, so neither goes dark while the dock is folded.
    static func foldedAvatarShown(vaultNews: Bool, messagesUnread: Bool) -> Bool {
        vaultNews || messagesUnread
    }
}
