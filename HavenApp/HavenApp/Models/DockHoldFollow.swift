import Foundation

/// Which dock buttons follow the shared hold menu's open state (DOCK-P1).
/// Only the button the hold opened draws it (it grows while its menu is
/// up); the others ignore it, so a hold redraws one button, not all five.
enum DockHoldFollow {
    /// The button's mirrored value after `isOpen` became `open`: open only
    /// on the button the hold opened. Any other stays false, so it does not
    /// redraw; one that showed open drops back when the menu shuts.
    static func mirror(open: Bool, openedHere: Bool) -> Bool {
        openedHere && open
    }
}
