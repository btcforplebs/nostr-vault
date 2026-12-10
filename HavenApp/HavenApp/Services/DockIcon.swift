#if os(macOS)
import AppKit

/// Settings › Startup › Show in Dock (Logen, 2026-12-10).
///
/// The Mac app used to be menu-bar only (`LSUIElement`). It now has a Dock
/// icon by default and this switch takes it away again. The menu bar item
/// stays either way.
///
/// Kept in `UserDefaults`, not `HavenConfig`: it belongs to this Mac (config
/// travels in backups and to other devices), and it has to be read in
/// `applicationWillFinishLaunching`, before the window or Dock icon appear.
/// No stored value means on, so a fresh install and an upgrade from the
/// menu-bar-only builds both get the icon.
@MainActor
enum DockIcon {
    static let defaultsKey = "showInDock"

    static var isShown: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The switch: remembers the choice and changes the Dock at once.
    static func set(_ shown: Bool) {
        UserDefaults.standard.set(shown, forKey: defaultsKey)
        apply(keepFront: true)
    }

    /// `.regular` shows the Dock icon and the app's menus; `.accessory` hides
    /// the icon, as `LSUIElement` did.
    ///
    /// Changing the policy while the app is in front can drop it behind the
    /// app below (going to `.accessory`), or leave the menu bar on the other
    /// app (going to `.regular`). `keepFront` activates again and fronts the
    /// window that was key, so flipping the switch never loses Settings.
    static func apply(keepFront: Bool = false) {
        let policy: NSApplication.ActivationPolicy = isShown ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let keyWindow = NSApp.keyWindow
        NSApp.setActivationPolicy(policy)
        guard keepFront else { return }
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            keyWindow?.makeKeyAndOrderFront(nil)
        }
    }
}
#endif
