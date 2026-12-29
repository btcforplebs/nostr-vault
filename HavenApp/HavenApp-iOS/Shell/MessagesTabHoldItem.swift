import SwiftUI

// MARK: - Messages Tab Hold Picker

/// The Messages tab: tap for the tab, swipe up (or hold) and slide onto DM
/// or a group, let go to open it (`DockHoldMenu`). DM sits right above the
/// finger, then every joined group; a red dot marks each with something
/// unread, the same dots as the Messages screen's top-left menu.
struct MessagesTabHoldItem<Label: View>: View {
    let selected: Bool
    /// Something unread in DM or a group: the tab's red dot.
    let unread: Bool
    /// A joined group's voice room is live (`GroupLiveBadge`): the LIVE tag.
    var live = false
    /// Selects or reselects the tab (the tab's own tap).
    let onTap: () -> Void
    /// Puts Messages on screen with nothing pushed over its list.
    let show: () -> Void
    /// On the Duo's side rail: the menu opens beside the tab.
    var beside = false
    @ViewBuilder let label: () -> Label

    var body: some View {
        DockHoldButton(onTap: onTap, entries: { entries(maxRows: .max) }, onPick: pick, beside: beside,
                       thumbCentered: true, editsDock: !beside, entriesFitting: { entries(maxRows: $0) }, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Messages")
            .accessibilityValue(GroupLive.tabValue(unread: unread, live: live))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Swipe up to pick DM or a group")
            .accessibilityAction { onTap() }
            .editDockAction(!beside)
    }

    /// Read when the hold lands, not observed: watching DMService and the
    /// groups would rebuild the dock on every message.
    private var groupRows: [MessagesDockMenu.GroupRow] {
        let groups = GroupService.shared
        let seen = GroupSeenStore.shared
        return groups.entries.map { entry in
            .init(ref: entry.ref,
                  name: GroupService.displayName(entry, state: groups.states[entry.ref]),
                  unread: seen.isLoudUnread(entry.ref, account: groups.account, groups: groups))
        }
    }

    private func entries(maxRows: Int) -> [DockHoldEntry] {
        let showing = selected
            ? MessagesTab.restored(UserDefaults.standard.string(forKey: "messages.tab") ?? "")
            : nil
        return MessagesDockMenu.items(directUnread: DMService.shared.totalUnreadCount > 0,
                                      groups: groupRows, showing: showing, maxRows: maxRows)
            .map(DockHoldEntry.init)
    }

    private func pick(_ id: String) {
        guard let list = MessagesDockMenu.pick(id, groups: GroupService.shared.entries.map(\.ref)) else { return }
        show()
        DMInboxRoute.shared.open(list)
    }
}

extension DockHoldEntry {
    init(_ item: DockMenuItem) {
        self.init(id: item.id, title: item.title, symbol: item.symbol,
                  isCurrent: item.current, hasNews: item.unread, dividerBelow: item.dividerBelow)
    }
}
