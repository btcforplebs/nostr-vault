import SwiftUI

// MARK: - Messages and WoT swipe-up menus

/// The Messages and WoT tabs with their swipe-up menus (Logen 2026-12-03):
/// a tap is still the tab's tap; a swipe up opens Messages and your relays, or the
/// web's levels and Search (`MessagesTabHoldItem`, `WOTTabHoldItem`).
extension BottomTabBar {
    func messagesHoldItem(beside: Bool = false) -> some View {
        // The bar observes `DMUnreadBadge` and `GroupUnreadBadge` and redraws this.
        let unread = messagesUnread
        return MessagesTabHoldItem(
            selected: selectedTab == 1,
            unread: unread,
            live: groupLive.any,
            onTap: {
                if selectedTab == 1 { messagesReselected() } else { selectedTab = 1 }
            },
            show: {
                messagesPath = NavigationPath()
                selectedTab = 1
            },
            beside: beside
        ) {
            tabItemLabel(index: 1, title: "Messages", icon: RailSection.symbol("messages"),
                         hasRedBadge: unread, isLive: groupLive.any)
        }
        // What a return pill of only messages points at.
        .messagesAnchor(.bottom)
    }

    func wotHoldItem(beside: Bool = false) -> some View {
        WOTTabHoldItem(
            selected: selectedTab == 3,
            side: web.side,
            onTap: wotTabTapped,
            show: { selectedTab = 3 },
            beside: beside
        ) {
            wotTabLabel
        }
    }

    func wotTabTapped() {
        if tapRun.register(tab: 3) == 3 {
            TabTripleTap.web()
            selectedTab = 3
            return
        }
        if selectedTab == 3 {
            NotificationCenter.default.post(name: .wotTabReselected, object: nil)
        } else {
            selectedTab = 3
        }
    }

    /// WoT, or WoR while the tab is on the river.
    var wotTabLabel: some View {
        tabItemLabel(index: 3, title: web.side.label, webSide: web.side)
    }
}
