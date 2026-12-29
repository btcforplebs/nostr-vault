import SwiftUI

/// Each group's notification setting (`GroupMuteRule`), per account, on this
/// device only, like `GroupSeenStore`'s read marks. Nothing is signed.
@MainActor
final class GroupMuteStore: ObservableObject {
    static let shared = GroupMuteStore()

    private static let defaultsKey = "messages.groupMute.v1"
    /// "<account hex>|<group canonical id>" → `GroupMuteRule.encode`.
    @Published private(set) var marks: [String: String]

    private init() {
        var stored = (UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
        // Timed mutes that ran out while the app was away.
        let now = Self.now
        stored = stored.filter { GroupMuteRule.effective(GroupMuteRule.decode($0.value), now: now) != .on }
        marks = stored
    }

    static var now: Int { Int(Date().timeIntervalSince1970) }

    private static func key(_ account: String, _ ref: GroupRef) -> String { account + "|" + ref.canonicalId }

    func setting(_ ref: GroupRef, account: String) -> GroupMuteRule.Setting {
        GroupMuteRule.decode(marks[Self.key(account, ref)])
    }

    /// The setting as it stands now (a lapsed timed mute reads On).
    func current(_ ref: GroupRef, account: String) -> GroupMuteRule.Setting {
        GroupMuteRule.effective(setting(ref, account: account), now: Self.now)
    }

    func isQuiet(_ ref: GroupRef, account: String) -> Bool {
        GroupMuteRule.isQuiet(setting(ref, account: account), now: Self.now)
    }

    func set(_ choice: GroupMuteRule.Choice, for ref: GroupRef, account: String) {
        guard !account.isEmpty else { return }
        let key = Self.key(account, ref)
        let value = GroupMuteRule.encode(GroupMuteRule.setting(for: choice, now: Self.now))
        guard marks[key] != value else { return }
        marks[key] = value
        UserDefaults.standard.set(marks, forKey: Self.defaultsKey)
    }

    /// "Muted until 3:40 PM" style line for the Notifications row and menus.
    static func summary(_ setting: GroupMuteRule.Setting) -> String {
        switch setting {
        case .on: return String(localized: "On")
        case .mentionsOnly: return String(localized: "Mentions only")
        case .forever: return String(localized: "Muted")
        case .until(let end):
            let date = Date(timeIntervalSince1970: TimeInterval(end))
            let style: Date.FormatStyle = Calendar.current.isDateInToday(date)
                ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()
            return String(localized: "Muted until \(date.formatted(style))")
        }
    }

    /// Factory Reset: every account's, here and on disk.
    func forgetForReset() {
        marks = [:]
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }
}
