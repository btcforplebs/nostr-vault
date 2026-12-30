import Foundation

/// Opens the Feed tab on the Groups feed at one relay: the Feed button in a
/// relay's chats, and "Open" on its page. `relay` is `GroupRef.relayURL`, as is.
@MainActor
enum GroupsFeedVisit {
    /// On the feed last used there.
    static func open(relay: String) { open(relay: relay, at: nil) }

    /// On one of its special feeds.
    static func open(relay: String, feed: RelayFeed) { open(relay: relay, at: .feed(feed)) }

    private static func open(relay: String, at spot: GroupsFeedSpot?) {
        GroupsFeedStore.shared.open(relay, at: spot)
        if FeedService.shared.feedMode != .groups { FeedService.shared.switchMode(.groups) }
        #if os(iOS)
        NotificationCenter.default.post(name: .havenOpenFeed, object: nil)
        #else
        MacWindow.show(tab: .feed)
        #endif
    }
}
