#if os(macOS)
import SwiftUI

extension MenuBarView {
    /// Every New Post of the Mac window: the rail, the side bar, the tab bar,
    /// ⌘N and the menu bar's. On the Relays and Groups feeds the post goes
    /// only to the relays on screen, as on iPhone, or nowhere (`NewPost`).
    func newPost() {
        composing = NewPost.context(from: selectedTab == .feed ? FeedService.shared.feedMode : nil)
    }
}
#endif
