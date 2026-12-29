import SwiftUI

/// The dock's screens and their order (`DockLayout`), kept on this device.
/// Nothing is saved until the first edit, so an untouched dock follows the
/// app's standard one.
@MainActor
final class DockLayoutStore: ObservableObject {
    static let shared = DockLayoutStore()
    private static let key = "nv-dock-layout"

    @Published private(set) var layout: DockLayout
    /// The edit sheet is up (`DockEditSheet`).
    @Published var isEditing = false

    private init() {
        layout = DockLayout(saved: UserDefaults.standard.string(forKey: Self.key))
    }

    func set(_ next: DockLayout) {
        guard next != layout else { return }
        layout = next
        UserDefaults.standard.set(next.saved, forKey: Self.key)
    }

    func reset() {
        layout = .standard
        UserDefaults.standard.removeObject(forKey: Self.key)
    }
}

// MARK: - Hold menu row

extension DockHoldEntry {
    static let editDockID = "dock.edit"

    /// The top row of every dock button's hold menu, past a line unless it
    /// is the only one (Relays).
    static func editDock(alone: Bool) -> DockHoldEntry {
        DockHoldEntry(id: editDockID, title: "Edit dock", symbol: "slider.horizontal.3", dividerBelow: !alone)
    }
}

extension View {
    /// "Edit dock" for VoiceOver, which can't slide through the hold menu.
    @ViewBuilder
    func editDockAction(_ offered: Bool) -> some View {
        if offered {
            accessibilityAction(named: "Edit dock") { DockLayoutStore.shared.isEditing = true }
        } else {
            self
        }
    }
}
