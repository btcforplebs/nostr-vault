import SwiftUI
#if os(iOS)
import UIKit
#endif

/// When a pushed thread page builds what sits under the opened note.
///
/// On an iPhone the page slides in, and UIKit needs the whole page laid out
/// before the slide can start. Replies, the likes panel and other responses
/// were most of that build, so the screen froze 200-570 ms after the tap
/// (RESEARCH NV_THREADED_TAP_ANIMATION 2026-12-11). They now come in on the
/// frame after the page's first: the tap answers at once, and the replies on
/// screen (the lists are lazy) are there as the slide runs, with no wait for
/// it to end. An iPad pane and the Mac show the page without a slide, so
/// they build it all at once.
enum BelowTheSlide {
    @MainActor static var waits: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }
}
