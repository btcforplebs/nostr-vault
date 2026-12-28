import SwiftUI

/// What this device has shown you of each group, per account, for the dot on
/// the Messages Groups tab (`GroupUnreadRule`). Kept on the device only:
/// groups have no read receipts, so another device keeps its own marks.
@MainActor
final class GroupSeenStore: ObservableObject {
    static let shared = GroupSeenStore()

    private static let defaultsKey = "messages.groupSeen.v1"
    /// "<account hex>|<group canonical id>" → newest message time shown.
    @Published private(set) var marks: [String: Int]

    private init() {
        marks = (UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: Int]) ?? [:]
    }

    private static func key(_ account: String, _ ref: GroupRef) -> String { account + "|" + ref.canonicalId }

    func seen(_ ref: GroupRef, account: String) -> Int? { marks[Self.key(account, ref)] }

    func isUnread(_ ref: GroupRef, account: String, groups: GroupService) -> Bool {
        guard !account.isEmpty, let state = groups.states[ref] else { return false }
        return GroupUnreadRule.isUnread(state.timeline.messages, seen: seen(ref, account: account))
    }

    /// True when any of the account's groups has something you haven't seen.
    /// Muted and Mentions-only groups (`GroupMuteStore`) are left out: their
    /// rows keep a grey dot, but they never light the tab, rail or dock.
    func anyUnread(account: String, groups: GroupService) -> Bool {
        let mutes = GroupMuteStore.shared
        return groups.entries.contains {
            !mutes.isQuiet($0.ref, account: account) && isUnread($0.ref, account: account, groups: groups)
        }
    }

    /// The red dot for a picker row (dock hold menu, top-left menu): never
    /// for a quiet group.
    func isLoudUnread(_ ref: GroupRef, account: String, groups: GroupService) -> Bool {
        !GroupMuteStore.shared.isQuiet(ref, account: account) && isUnread(ref, account: account, groups: groups)
    }

    /// Takes a loaded group's history as read the first time it is seen here.
    func baselineLoaded(account: String, groups: GroupService) {
        guard !account.isEmpty else { return }
        var changed = false
        for entry in groups.entries {
            let key = Self.key(account, entry.ref)
            guard marks[key] == nil, let state = groups.states[entry.ref], state.loaded else { continue }
            marks[key] = GroupUnreadRule.baseline(state.timeline.messages)
            changed = true
        }
        if changed { save() }
    }

    /// The group is open: everything in it is read.
    func markOpened(_ ref: GroupRef, account: String, messages: [GroupMessage]) {
        guard !account.isEmpty else { return }
        let key = Self.key(account, ref)
        let next = GroupUnreadRule.opened(messages, seen: marks[key])
        guard marks[key] != next else { return }
        marks[key] = next
        save()
    }

    private func save() { UserDefaults.standard.set(marks, forKey: Self.defaultsKey) }

    /// Factory Reset: every account's, here and on disk.
    func forgetForReset() {
        marks = [:]
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }
}
