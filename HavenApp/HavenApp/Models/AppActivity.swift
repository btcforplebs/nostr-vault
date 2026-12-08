#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// App foreground notifications. Not `scenePhase`: the iOS app hosts SwiftUI
/// from a UIKit scene delegate, where it never reports `.active`.
enum AppActivity {
    #if os(iOS)
    static let didBecomeActive = UIApplication.didBecomeActiveNotification
    static let willResignActive = UIApplication.willResignActiveNotification
    #else
    static let didBecomeActive = NSApplication.didBecomeActiveNotification
    static let willResignActive = NSApplication.willResignActiveNotification
    #endif
}
