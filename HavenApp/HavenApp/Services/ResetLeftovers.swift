import Foundation
import UserNotifications
#if os(iOS)
import WidgetKit
#endif

/// What a factory reset must clear outside Application Support, so the app
/// afterwards looks like a fresh install: saved key passwords in the
/// keychain, pending and delivered notifications, and on iOS the widget
/// snapshot and thumbnails (shared keychain items the widgets read), every
/// account's unsent group messages, the list of accounts already asked about, what
/// the app would save again from memory (`ResetMemory`), and the
/// FIPS mesh key and switches, so the next mesh start has a new npub.
@MainActor
enum ResetLeftovers {
    static func clear() {
        CredentialStore.deleteAll()
        // The sweep of settings that follows only knows the main account.
        GroupUnsentStore.forgetAll()
        CopyAccountsSync.shared.forgetForReset()
        ResetMemory.clear()

        let notifications = UNUserNotificationCenter.current()
        notifications.removeAllPendingNotificationRequests()
        notifications.removeAllDeliveredNotifications()

        #if os(iOS)
        FipsMeshService.shared.stopForReset()
        #elseif os(macOS)
        MacFipsMeshService.shared.stopForReset()
        #endif
        MeshIdentityReset.clear()

        #if os(iOS)
        NVSharedStore.clear()
        NVThumbnailStore.clear()
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
