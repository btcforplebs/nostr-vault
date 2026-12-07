import Combine
import Foundation

/// Whether any of the active account's groups has something unread
/// (`GroupSeenStore`), on its own for the tab bar and rails, like
/// `DMUnreadBadge`: the dock redraws only when the answer flips, not on
/// every group message. The Messages dot is DM unread or this.
@MainActor
final class GroupUnreadBadge: ObservableObject {
    static let shared = GroupUnreadBadge()
    @Published private(set) var any = false

    func set(_ value: Bool) {
        if value != any { any = value }
    }
}

extension GroupService {
    /// Keeps `GroupUnreadBadge` in step with the groups and the seen marks.
    /// Also takes each group's history as read the first time it loads,
    /// here rather than only when the Messages screen opens, so a group
    /// joined before it was ever opened still lights the dot (and alerts)
    /// for what comes after.
    func followUnreadBadge(into bag: inout Set<AnyCancellable>) {
        let seen = GroupSeenStore.shared
        objectWillChange.map { _ in () }
            .merge(with: seen.objectWillChange.map { _ in () },
                   GroupMuteStore.shared.objectWillChange.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshUnreadBadge() }
            .store(in: &bag)
        refreshUnreadBadge()
    }

    func refreshUnreadBadge() {
        let seen = GroupSeenStore.shared
        seen.baselineLoaded(account: account, groups: self)
        GroupUnreadBadge.shared.set(seen.anyUnread(account: account, groups: self))
    }
}
