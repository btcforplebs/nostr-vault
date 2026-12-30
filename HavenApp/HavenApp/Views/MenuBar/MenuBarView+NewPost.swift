#if os(macOS)
import SwiftUI

extension MenuBarView {
    /// Every New Post of the Mac window: the rail, the side bar, the tab bar,
    /// ⌘N and the menu bar's. On the Groups feed the post goes only to the
    /// relay on screen, as on iPhone, or nowhere (`GroupsFeedPost`).
    func newPost() {
        if selectedTab == .feed, FeedService.shared.feedMode == .groups {
            composing = GroupsFeedPost.compose()
        } else {
            composing = ComposeContext(replyTo: nil, quoteTo: nil)
        }
    }
}
#endif
