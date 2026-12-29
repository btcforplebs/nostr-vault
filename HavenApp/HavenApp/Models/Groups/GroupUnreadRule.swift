import Foundation

/// The two tabs at the top of Messages (Logen 2026-12-03): Direct holds 1:1
/// chats and multi-person rooms, Groups holds relay (NIP-29) groups. The last
/// one picked is remembered by its raw value.
enum MessagesTab: String, CaseIterable {
    case direct
    case groups

    /// The saved choice, or Direct for anything unknown (a first launch).
    static func restored(_ raw: String) -> MessagesTab { MessagesTab(rawValue: raw) ?? .direct }
}

/// When a group counts as unread, for the dot on the Groups tab. Groups have
/// no read receipts, so this device remembers the newest message time it has
/// shown you for each group (`seen`) and compares.
enum GroupUnreadRule {
    /// The newest message from someone else, or nil when there is none.
    /// Your own messages never make a group unread.
    static func newestFromOthers(_ messages: [GroupMessage]) -> Int? {
        messages.lazy.filter { !$0.isFromMe }.map(\.createdAt).max()
    }

    /// Unread when someone else wrote after what you last saw. A group with
    /// no record yet is not unread: its history is taken as read the first
    /// time it loads (`baseline`), so updating the app doesn't light every group.
    static func isUnread(_ messages: [GroupMessage], seen: Int?) -> Bool {
        guard let seen, let newest = newestFromOthers(messages) else { return false }
        return newest > seen
    }

    /// How many messages from others came after `seen`, for "3 new" on the group's page.
    static func newCount(_ messages: [GroupMessage], seen: Int?) -> Int {
        guard let seen else { return 0 }
        return messages.filter { !$0.isFromMe && $0.createdAt > seen }.count
    }

    /// The `seen` mark to record for a group whose history just loaded and
    /// has no record: its newest message (0 for an empty group, so the first
    /// message to arrive later counts as unread).
    static func baseline(_ messages: [GroupMessage]) -> Int {
        messages.map(\.createdAt).max() ?? 0
    }

    /// The mark after opening a group: everything shown is read. Never moves back.
    static func opened(_ messages: [GroupMessage], seen: Int?) -> Int {
        max(seen ?? 0, messages.map(\.createdAt).max() ?? 0)
    }
}
