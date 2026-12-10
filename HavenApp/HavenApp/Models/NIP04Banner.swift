import Foundation

/// The DM "Some messages use NIP-04 (legacy encryption)" banner, closed with its ✕ (Logen 12-10).
/// Once closed it stays hidden on this device for every conversation. A setting on this device only:
/// never published, never synced to the account (UserDefaults, not config.json). Twin of Android
/// Nip04BannerStore and web nip04-banner.js.
enum NIP04Banner {
    /// `@AppStorage(NIP04Banner.storageKey)` in DMThreadView.
    static let storageKey = "dm.nip04BannerDismissed"

    /// Shown while the chat has a NIP-04 message and the banner was never closed here.
    static func shows(hasNIP04Messages: Bool, dismissed: Bool) -> Bool {
        hasNIP04Messages && !dismissed
    }

    static func isDismissed(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    static func dismiss(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: storageKey)
    }
}
