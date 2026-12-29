import Foundation

/// "Open" on a relay's special feed: the Feed tab's Relays feed on that one
/// address. The Relays feed reads the relays you picked for it, and a post
/// from it goes only to those, so the pick itself changes, and yours is
/// kept here to go back to (`RelayFeedVisitBar`). Picking relays by hand
/// ends the visit.
@MainActor
final class RelayFeedVisit: ObservableObject {
    static let shared = RelayFeedVisit()

    typealias Visit = RelayVisitedFeed

    private static let key = "groups.feedVisit.v1"
    @Published private var visit: Visit?

    private init() {
        visit = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Visit.self, from: $0) }
    }

    /// The visit the Relays feed is on, if it still reads only that address.
    func current(account: String, picked: [String]) -> Visit? {
        visit.flatMap { $0.isOn(account: account, picked: picked) ? $0 : nil }
    }

    /// Shows the feed at `address` in the Feed tab. False when it can't be read there.
    @discardableResult
    func open(_ address: String, title: String) -> Bool {
        let account = ConfigService.shared.activeAccountHexPubkey
        guard !account.isEmpty, let url = RelaysFeedSelection.normalise(address) else { return false }
        let store = RelaysFeedStore.shared
        var next = store.selection
        keep(.opening(url, title: title, account: account, picked: next.selected, last: visit))
        next.selected = [url]
        store.save(next)
        if FeedService.shared.feedMode != .relays { FeedService.shared.switchMode(.relays) }
        #if os(iOS)
        NotificationCenter.default.post(name: .havenOpenFeed, object: nil)
        #else
        MacWindow.show(tab: .feed)
        #endif
        return true
    }

    /// Back to the relays you had picked.
    func end() {
        guard let visit else { return }
        let store = RelaysFeedStore.shared
        if visit.isOn(account: ConfigService.shared.activeAccountHexPubkey, picked: store.selection.selected) {
            var next = store.selection
            next.selected = visit.before
            store.save(next)
        }
        keep(nil)
    }

    private func keep(_ next: Visit?) {
        visit = next
        UserDefaults.standard.set(next.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }

    /// Factory Reset: the visit and the relays picked before it.
    func forgetForReset() { keep(nil) }
}
