import Foundation

/// Every request that opens a page of the Vault, each answered by both
/// window roots (iOS ContentView, Mac MenuBarView) going to the Vault and by
/// the Vault going to that page. The Mac root used to list its own and left
/// out `havenOpenRelayActivity`, so the Vault pill and the globe's "N
/// bounced" link did nothing on Mac (V-A3).
enum VaultOpenRequests {
    static let names: [Notification.Name] = [
        .havenOpenRelayActivity,
        .havenOpenRelayNotes,
        .havenOpenRelayLikes,
        .havenOpenRelayZaps,
        .havenOpenRelayFollowers,
    ]
}
