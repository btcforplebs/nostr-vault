import Foundation

extension Notification.Name {
    /// Posted after the media cache is cleared, so open views re-read where each file lives.
    static let havenMediaCacheCleared = Notification.Name("com.haven.mediaCacheCleared")
    /// Posted after a delete request for your own posts; `object` is the
    /// set of event ids, so views holding their own copy of a post drop it.
    static let havenOwnEventsDeleted = Notification.Name("com.haven.ownEventsDeleted")
    /// Posted when a note you wrote is signed and handed off to send;
    /// `object` is its `FeedNote`, so your open profile shows it at once
    /// rather than after a refresh (meshign#33). Taken back by
    /// `havenOwnEventsDeleted` if the send is undone.
    static let havenOwnNotePosted = Notification.Name("com.haven.ownNotePosted")
    /// Posted when the user taps a push notification about a relay event — navigates to Viewer tab.
    static let havenOpenViewer = Notification.Name("com.haven.openViewer")
    /// Posted when the user taps a push notification about a following feed note — navigates to Feed tab.
    static let havenOpenFeed   = Notification.Name("com.haven.openFeed")
    /// Posted when the user taps a DM notification — opens the DM inbox.
    static let havenOpenDMInbox = Notification.Name("OpenDMInbox")
    /// Posted when the user taps a mention/reply notification — opens the note detail.
    static let havenOpenMentions = Notification.Name("OpenMentions")
    /// Posted when the user taps a zap notification — opens relay page zaps section.
    static let havenOpenRelayZaps = Notification.Name("com.haven.openRelayZaps")
    static let havenOpenRelayBookmarks = Notification.Name("com.haven.openRelayBookmarks")
    /// Posted to navigate to wallet.
    static let havenOpenWallet = Notification.Name("OpenWallet")
    /// A Live now widget tap. Object: the `LiveStream` to play.
    static let havenOpenLiveStream = Notification.Name("OpenLiveStream")
    /// The Profile tab was tapped while showing: back to the top, fetched fresh.
    static let havenProfileScrollToTop = Notification.Name("ProfileScrollToTop")
    /// Switch to the Profile tab (your own profile, opened from elsewhere).
    static let havenShowMyProfileTab = Notification.Name("com.haven.showMyProfileTab")
    /// Posted when the user taps a reaction notification — opens relay page likes section.
    static let havenOpenRelayLikes = Notification.Name("com.haven.openRelayLikes")
    /// Posted when the user taps a new-follower notification — switches the
    /// relay page to its Followers list (the profile opens via havenOpenProfile).
    static let havenOpenRelayFollowers = Notification.Name("com.haven.openRelayFollowers")
    /// Opens the Vault (the iOS Vault tab, the Mac's Notes) on its "Vault"
    /// list: the return pill was tapped.
    static let havenOpenVault = Notification.Name("com.haven.openVault")
    /// Opens the Vault with a search running. Posted by `VaultSearchRequest`.
    static let havenOpenVaultSearch = Notification.Name("com.haven.openVaultSearch")
    /// Switches the Vault tab to its first list, "Vault": everything new.
    static let havenOpenRelayActivity = Notification.Name("com.haven.openRelayActivity")
    /// Posted when the user taps a repost notification — opens relay page notes section.
    static let havenOpenRelayNotes = Notification.Name("com.haven.openRelayNotes")
    /// Posted after a relay-tab route when a notification names one event — the
    /// relay tab scrolls to it. The target itself is parked in `RelayFocus.pending`.
    static let havenFocusRelayEvent = Notification.Name("com.haven.focusRelayEvent")
    /// Posted after `havenOpenFeed` when a tapped notification has a post to
    /// open. The post itself is parked in `NotificationOpen.pending`.
    static let havenOpenNotificationNote = Notification.Name("com.haven.openNotificationNote")
    /// Posted when the user taps feed relays in the dashboard — navigates to Settings > Feed Relays.
    static let havenOpenFeedRelaySettings = Notification.Name("com.haven.openFeedRelaySettings")
    /// Posted by the FIPS link on Media Servers (Mac): switches Settings to FIPS Mesh.
    static let havenOpenFipsMeshSettings = Notification.Name("com.haven.openFipsMeshSettings")
    /// Posted by "Edit media servers" on Relays (Mac): switches Settings to Media Servers.
    static let havenOpenMediaServerSettings = Notification.Name("com.haven.openMediaServerSettings")
    /// Posted by the Mac Go menu after it parks a tab in `MacWindow.pendingTab`.
    static let havenSelectMainTab = Notification.Name("com.haven.selectMainTab")
    /// Posted to open the Settings view from any context (e.g. profile toolbar, footer gear).
    static let havenOpenSettings = Notification.Name("com.haven.openSettings")
    /// Posted by FeedView when scroll direction changes — object is Bool (true = scrolling down = collapse tab bar).
    static let feedScrollDirectionChanged = Notification.Name("com.haven.feedScrollDirectionChanged")
    /// Posted by the collapsed tab bar to trigger compose in the active tab.
    static let composeFromTabBar = Notification.Name("com.haven.composeFromTabBar")
    /// Posted by the collapsed tab bar (or menu bar) to open the relay dashboard.
    static let openRelayDashboard = Notification.Name("com.haven.openRelayDashboard")

    /// Widget deep links. Search and Media had no existing route because
    /// nothing else needed to open them programmatically.
    static let havenOpenSearch = Notification.Name("com.haven.openSearch")
    /// ⌘F on an iPad keyboard, or the widget's Search: the WoT page opens its
    /// global search. Posted with a `SearchFocusRequest` made.
    static let havenFocusSearch = Notification.Name("com.haven.focusSearch")
    /// ⌘R on an iPad keyboard: refresh what the tab is showing. `object` is
    /// the tab's index (Int), so only the showing tab's view acts on it.
    static let havenRefreshTab = Notification.Name("com.haven.refreshTab")
    static let havenOpenMedia = Notification.Name("com.haven.openMedia")
    /// The WOT tab was tapped while showing: its globe goes back to you.
    static let wotTabReselected = Notification.Name("com.haven.wotTabReselected")
    /// "Open in WoT" from a profile's or a post's globe: the WOT tab, with the
    /// person in `WOTOpenRequest` picked out (iOS; the Mac has no WOT tab).
    static let havenOpenWOT = Notification.Name("com.haven.openWOT")
    /// Run the Media tab's Magic Paste. Posted after `havenOpenMedia` when the
    /// Mosaic widget's wand is tapped, so one tap gets the same result as
    /// Media tab -> + -> Magic Paste.
    static let havenMagicPaste = Notification.Name("com.haven.magicPaste")
    /// Upload what the share sheet left in the App Group inbox (NVShareInbox).
    /// Posted after `havenOpenMedia` by the share notification and app launch.
    static let havenImportShareInbox = Notification.Name("com.haven.importShareInbox")

    /// A `nostr:` link opened from outside the app. `object` is the hex pubkey
    /// (`havenOpenProfile`), or the hex event id / `naddr1…` (`havenOpenNote`).
    static let havenOpenProfile = Notification.Name("com.haven.openProfile")
    /// A profile link opened before setup is done: the person who told you
    /// about Nostr Vault (hex pubkey). Setup's referrer step starts on them.
    static let havenSetupReferrer = Notification.Name("com.haven.setupReferrer")
    static let havenOpenNote = Notification.Name("com.haven.openNote")
}

/// ⌘F asked for global search. A WoT page that isn't built when the
/// notification goes out reads this when it appears; whichever side runs
/// first clears it. A request left behind by a switch that never showed
/// WoT goes stale rather than opening search on a later visit.
enum SearchFocusRequest {
    /// Monotonic, so a wall-clock step can't age a request early or late.
    @MainActor private static var requestedAt: ContinuousClock.Instant?

    /// Search is on the WoT page, so the tab leaves the river for it.
    @MainActor static func request() {
        requestedAt = .now
        WebSideStore.shared.show(.trust)
    }

    /// True once per request, and only while it is fresh.
    @MainActor static func take() -> Bool {
        defer { requestedAt = nil }
        guard let requestedAt else { return false }
        return requestedAt.duration(to: .now) < .seconds(3)
    }
}
