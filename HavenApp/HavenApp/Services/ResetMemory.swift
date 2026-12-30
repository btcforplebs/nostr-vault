import Foundation

/// Factory Reset: what the app holds in memory and saves again by itself, for
/// every account that was here. On iOS the app keeps running after a reset, so
/// clearing only the disk let these write the old accounts' keys back, and
/// streaming could pay on. Runs before the settings are swept
/// (`AccountDataSweep.removeSettings(holding:)` takes what is only on disk).
/// A new store that keeps accounts in a shared setting belongs here.
@MainActor
enum ResetMemory {
    static func clear() {
        // Money first: nothing is counted or paid from here on.
        ValueStreamService.shared.forgetForReset()
        PendingPayments.shared.forgetForReset()
        // What plays keeps saving its place: stopped, then forgotten.
        MusicPlayerService.shared.stop()
        AudioResumeStore.shared.forgetForReset()
        MusicFeedState.shared.clearRecentArtists()

        AccountUnreadStore.shared.forgetForReset()
        GroupSeenStore.shared.forgetForReset()
        GroupMuteStore.shared.forgetForReset()
        // The visit first: it keeps the relays picked before it.
        RelayFeedVisit.shared.forgetForReset()
        RelaysFeedStore.shared.forgetForReset()
        GroupsFeedStore.shared.forgetForReset()
        RelayPageStore.shared.forgetForReset()
        MessagesRelays.shared.forgetForReset()
        MuteListStore.shared.forgetForReset()
        DroppedPostsStore.shared.forgetForReset()
        EmojiPaletteStore.shared.forgetForReset()
        MediaCacheService.shared.forgetNotFoundForReset()

        #if os(iOS)
        HomeVaultSender.shared.forgetForReset()
        BrowserRelaySender.shared.setRelay(nil)
        DesktopVaultStatusStore.shared.forgetForReset()
        #endif
    }
}
