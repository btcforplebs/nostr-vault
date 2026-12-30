import Foundation

/// The dock's screens, left to right, the same for everyone (Logen
/// 2026-12-29). `tab` is a screen's fixed number in `iPhoneTabView`: links,
/// notifications and swipe menus go by it. WoT's has two sides (`WebSide`).
enum DockScreen: String, CaseIterable, Identifiable {
    case feed, messages, profile, wot, vault

    var id: String { rawValue }

    var tab: Int {
        switch self {
        case .feed: 0
        case .messages: 1
        case .profile: 2
        case .wot: 3
        case .vault: 4
        }
    }
}
