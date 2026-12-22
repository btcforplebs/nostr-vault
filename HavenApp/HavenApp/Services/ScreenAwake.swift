#if os(iOS)
import UIKit

/// The one owner of `isIdleTimerDisabled`: the screen stays on while the
/// Vault on a charger wants it (FipsMeshService) or a site is hosting
/// (NsitePhoneHost). Each sets its own wish; neither can turn the other's off.
@MainActor
enum ScreenAwake {
    private static var mesh = false
    private static var nsite = false

    static func set(mesh on: Bool) { mesh = on; apply() }
    static func set(nsite on: Bool) { nsite = on; apply() }

    private static func apply() { UIApplication.shared.isIdleTimerDisabled = mesh || nsite }
}
#endif
