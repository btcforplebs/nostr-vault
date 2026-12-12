import SwiftUI
#if os(iOS)
import UIKit
#endif

/// When a pushed thread page builds what sits under the opened note.
///
/// On an iPhone the page slides in, and UIKit needs the whole page laid out
/// before the slide can start. Replies, the likes panel and other responses
/// were most of that build, so the screen froze 200-570 ms after the tap and
/// then the slide dropped frames (RESEARCH NV_THREADED_TAP_ANIMATION
/// 2026-12-11). They now fade in once the slide is over. An iPad pane and the
/// Mac show the page without a slide, so they build it all at once.
enum BelowTheSlide {
    @MainActor static var waits: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    /// From the page's first task to just past the end of the push: the page
    /// starts its slide about 0.15 s after that and slides for about 0.5 s.
    /// At 0.45 s the reveal's build (100 ms for 24 replies) froze the
    /// slide's last frames.
    static let wait: UInt64 = 650_000_000
}
