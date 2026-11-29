import Foundation

/// Settings › Appearance › Posts: how a list of posts is drawn.
///
/// - `carded`: each post in its own rounded card with a gap between cards
///   (the default, the look the app always had).
/// - `uncarded`: posts stacked flat, edge to edge, with one thin glowing
///   accent line between them where the card gap was.
///
/// Saved in UserDefaults under `postStyle` as "carded" or "uncarded". Web and
/// Android keep the same key and values so the choice can sync later.
enum PostStyle: String, CaseIterable, Identifiable {
    case carded
    case uncarded

    static let storageKey = "postStyle"

    var id: String { rawValue }

    /// The words on the picker. Never "theme".
    var title: String {
        switch self {
        case .carded: return "Carded"
        case .uncarded: return "Uncarded"
        }
    }

    /// The saved value; anything unknown (or nothing saved) is Carded.
    init(setting: String) {
        self = PostStyle(rawValue: setting) ?? .carded
    }

    var isCarded: Bool { self == .carded }
}
