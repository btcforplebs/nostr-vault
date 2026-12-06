import Foundation

/// When a group chat message raises a notice, and what it says (Logen
/// 2026-12-06: groups get the same in-app pill and system alert as DMs, and
/// a group message is never called a DM).
///
/// Pure Foundation so MediaLogicTests can compile and test it directly.
enum GroupAlertRule {
    /// The marker-style type a group notice travels under
    /// (`LocalNotificationService`, `ReturnSummary`).
    static let type = "group"
    /// userInfo keys a group alert carries, so a tap can open that group.
    static let relayKey = "group_relay"
    static let groupIdKey = "group_id"
    static let nameKey = "group_name"

    /// What a group message does on arrival. Same shape as `DMAlertGate.Arrival`.
    typealias Arrival = DMAlertGate.Arrival

    /// - Parameters:
    ///   - live: it came after the group's history finished loading (EOSE),
    ///     so it is new, not the backlog read at launch.
    ///   - seen: the group's mark in `GroupSeenStore`; nil before the
    ///     history was ever taken as read, when nothing alerts.
    ///   - onScreen: the group's chat is open and the app is in front.
    static func arrival(sender: String, createdAt: Int, isFromMe: Bool, live: Bool, seen: Int?,
                        ownAccounts: Set<String>, blocked: Set<String>, onScreen: Bool) -> Arrival {
        guard live, let seen, createdAt > seen else { return .none }
        guard DMAlertGate.alerts(sender: sender, isFromMe: isFromMe, ownAccounts: ownAccounts,
                                 blocked: blocked, inInbox: true, onScreen: false) else { return .none }
        return onScreen ? .ping : .alert
    }

    /// The group's name, as the notice title. Never "DM".
    static func title(groupName: String?) -> String {
        let name = groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Group chat" : name
    }

    /// "Alice: see you there" with "Show message text" on; "New message
    /// from Alice" with it off (the DM rule: text stays in the app unless asked).
    static func body(senderName: String?, text: String, showsText: Bool) -> String {
        let who = senderName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = (who?.isEmpty == false) ? who : nil
        if showsText, let line = NotificationPolicy.dmPreview(text) {
            return named.map { "\($0): \(line)" } ?? line
        }
        return named.map { "New message from \($0)" } ?? "New message"
    }
}
