import Foundation

/// A screen the dock can hold. `tab` is the screen's fixed number in
/// `iPhoneTabView`: links, notifications and swipe menus go by it, so
/// reordering the dock never changes where they land.
enum DockScreen: String, CaseIterable, Identifiable {
    case feed, messages, profile, wot, vault, relays

    var id: String { rawValue }

    var tab: Int {
        switch self {
        case .feed: 0
        case .messages: 1
        case .profile: 2
        case .wot: 3
        case .vault: 4
        case .relays: 5
        }
    }
}

/// Which screens sit in the dock, left to right. Always has Vault (Settings
/// lives there), never more than `maxScreens`, never one twice.
struct DockLayout: Equatable {
    static let maxScreens = 5
    static let standard = DockLayout([.feed, .messages, .profile, .wot, .vault])

    private(set) var shown: [DockScreen]

    /// Repeats drop out; without Vault, Vault goes last, in the fifth place if need be.
    init(_ screens: [DockScreen]) {
        var clean: [DockScreen] = []
        for screen in screens where !clean.contains(screen) { clean.append(screen) }
        if !clean.contains(.vault) { clean = clean.prefix(Self.maxScreens - 1) + [.vault] }
        while clean.count > Self.maxScreens, let last = clean.lastIndex(where: { $0 != .vault }) {
            clean.remove(at: last)
        }
        shown = clean
    }

    /// What was saved; the standard dock when nothing was. Names this app
    /// doesn't have (a newer app's screen) are left out.
    init(saved: String?) {
        guard let saved else { self = .standard; return }
        self.init(saved.split(separator: ",").compactMap { DockScreen(rawValue: String($0)) })
    }

    var saved: String { shown.map(\.rawValue).joined(separator: ",") }

    /// The screens left out, in their usual order.
    var hidden: [DockScreen] { DockScreen.allCases.filter { !shown.contains($0) } }
    var isFull: Bool { shown.count >= Self.maxScreens }

    /// The screen the app opens on: Feed, or the dock's first when Feed is out.
    var start: DockScreen { shown.contains(.feed) ? .feed : shown[0] }

    static func canRemove(_ screen: DockScreen) -> Bool { screen != .vault }

    func adding(_ screen: DockScreen) -> DockLayout {
        isFull ? self : DockLayout(shown + [screen])
    }

    func removing(_ screen: DockScreen) -> DockLayout {
        Self.canRemove(screen) ? DockLayout(shown.filter { $0 != screen }) : self
    }

    /// `List.onMove`'s offsets.
    func moving(from source: IndexSet, to destination: Int) -> DockLayout {
        let picked = source.filter(shown.indices.contains).map { shown[$0] }
        let at = destination - source.filter { $0 < destination }.count
        var rest = shown.filter { !picked.contains($0) }
        rest.insert(contentsOf: picked, at: max(0, min(at, rest.count)))
        return DockLayout(rest)
    }
}
