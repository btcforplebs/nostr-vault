import SwiftUI

/// The dock's screens and their order (`DockLayout`), kept on this device.
/// Nothing is saved until the first edit, so an untouched dock follows the
/// app's standard one.
@MainActor
final class DockLayoutStore: ObservableObject {
    static let shared = DockLayoutStore()
    private static let key = "nv-dock-layout"

    @Published private(set) var layout: DockLayout
    /// The Dock settings sheet is up, asked for from Profile's hold menu.
    @Published var isEditing = false
    /// A screen Dock settings asked to open; the tab view takes it.
    @Published var opening: DockScreen?
    /// The dock is what's on screen, not a side rail (which has its own
    /// Edit): Settings offers Dock settings only then.
    @Published var isInUse = true

    /// Settings opens from Profile and its dock button. With Profile out of
    /// the dock, the Vault's page menu has App settings instead.
    var needsSettingsInVault: Bool { isInUse && !layout.shown.contains(.profile) }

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
