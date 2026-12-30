import Foundation

/// Stand-in until the Groups feed is merged, which brings the real file at
/// this path: opens the Feed tab.
@MainActor
enum GroupsFeedVisit {
    static func open(relay: String) {
        #if os(iOS)
        NotificationCenter.default.post(name: .havenOpenFeed, object: nil)
        #else
        MacWindow.show(tab: .feed)
        #endif
    }
}
