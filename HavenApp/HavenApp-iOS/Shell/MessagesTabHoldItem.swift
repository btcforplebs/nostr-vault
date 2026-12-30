import SwiftUI

// MARK: - Messages Tab Hold Picker

/// The Messages tab: tap for the tab, swipe up (or hold) and slide onto
/// Messages or one of your group relays, let go to open it (`DockHoldMenu`).
/// Messages sits right above the finger, then the relays in the order of the
/// row on top of Messages; a red dot marks each with something unread.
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
                       thumbCentered: true, entriesFitting: { entries(maxRows: $0) }, label: label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Messages")
            .accessibilityValue(GroupLive.tabValue(unread: unread, live: live))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Swipe up to pick Messages or a relay")
            .accessibilityAction { onTap() }
    }

    /// Read when the hold lands, not observed: watching the messages would
    /// rebuild the dock on every one.
    private func entries(maxRows: Int) -> [DockHoldEntry] {
        let relays = MessagesRelays.shared
        let showing: MessagesDockMenu.Pick? = selected ? relays.showing.map { .relay($0) } ?? .inbox : nil
        return MessagesDockMenu.items(
            directUnread: DMService.shared.totalUnreadCount > 0,
            relays: relays.rows.map {
                .init(url: $0.url, name: CleanMode.shown($0.name), icon: $0.iconURL, unread: $0.unread > 0)
            },
            showing: showing, maxRows: maxRows)
            .map(DockHoldEntry.init)
    }

    private func pick(_ id: String) {
        guard let pick = MessagesDockMenu.pick(id, relays: MessagesRelays.shared.rows.map(\.url)) else { return }
        show()
        DMInboxRoute.shared.open(pick)
    }
}

extension DockHoldEntry {
    init(_ item: DockMenuItem) {
        self.init(id: item.id, title: item.title, symbol: item.symbol,
                  isCurrent: item.current, hasNews: item.unread, avatarURL: item.picture, isRelay: item.isRelay,
                  dividerBelow: item.dividerBelow)
    }
}
