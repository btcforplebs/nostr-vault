import SwiftUI
import UIKit

// MARK: - iOS ContentView

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @EnvironmentObject var configService: ConfigService
    @EnvironmentObject var relayManager: RelayProcessManager

    @State private var selectedTab = DockScreen.feed.tab
    @State private var pendingMentionNoteId: IdentifiableString?
    @State private var pendingProfilePubkey: IdentifiableString?

    init() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: UIColor(Color.ink)]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor(Color.ink)]
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
    }

    /// While the vault comes up (or restarts, e.g. right after Jump in), a
    /// plain line where the empty feed would be (the relay is down, so the
    /// lists are empty), clear of the headers' buttons.
    @ViewBuilder private var vaultStartingPill: some View {
        if ImportJobs.vaultStarting(booting: relayManager.isBooting || relayManager.state == .booting,
                                    stopping: relayManager.state == .stopping,
                                    applyingConfig: relayManager.isApplyingConfig) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(ImportJobs.startingLine)
                    .font(.appSystem(size: 14, weight: .medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }

    var body: some View {
        Group {
            if !configService.config.hasCompletedSetup {
                SetupWizardView {
                    relayManager.startRelay(config: configService.config)
                }
            } else {
                // iPhone and iPad alike: the bottom dock and the phone's
                // headers. the tab view itself only adds a note beside the
                // list when an iPad is in landscape.
                iPhoneTabView(selectedTab: $selectedTab)
                    .overlay { vaultStartingPill }
            }
        }
        // Every scroll view in the app, not just the Feed's: under a top bar
        // whose items draw their own glass, iOS 26 otherwise picks the hard
        // edge, a solid black band with a cut line.
        .softTopScrollEdge()
        // Accounts a later copy or catch-up brought over: asked, never added unasked.
        .copyAccountsAsk(enabled: configService.config.hasCompletedSetup)
        // The keychain refused the owner's key (ConfigService+PlainOwnerKey).
        .ownerKeyNotSavedAlert()
        .onAppear {
            DMService.shared.startListening()
            GroupService.shared.start()
            // Auto-connect NIP-46 remote signer if configured
            if configService.config.hasCompletedSetup && configService.config.activeSigningMode() == "nip46" {
                NIP46Service.shared.connectFromConfig()
            }
            // A notification tapped on a cold start routes before this view
            // exists, so its tab switch went nowhere; the target is still parked.
            if RelayFocus.pending != nil {
                selectedTab = 4 // Vault tab, relay half
                VaultSection.shared.showsMedia = false
            }
            clearCoversForNotificationNote()
            // Replay any queued notification action from a cold start
            if let action = AppDelegate.pendingAction {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    AppDelegate.dispatchAction(action)
                }
            }
        }
        .onChange(of: relayManager.isRunning) { _, running in
            if running, let action = AppDelegate.pendingAction {
                AppDelegate.dispatchAction(action)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenViewer)) { _ in
            selectedTab = 4 // Vault tab, relay half
            VaultSection.shared.showsMedia = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenFeed)) { _ in
            selectedTab = 0 // Feed tab
            clearCoversForNotificationNote()
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenSearch)) { _ in
            openWOTSearch()
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenMedia)) { _ in
            selectedTab = 4 // Vault tab, Media half
            VaultSection.shared.showsMedia = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenDMInbox)) { note in
            selectedTab = 1 // Messages tab
            DMInboxRoute.shared.open(note.object as? String)
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenMentions)) { notification in
            selectedTab = 0 // Feed tab
            if let eventId = notification.object as? String {
                pendingMentionNoteId = IdentifiableString(id: eventId)
            }
        }
        // A `nostr:` link from another app opens over the current tab.
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenNote)) { notification in
            if let id = notification.object as? String {
                pendingMentionNoteId = IdentifiableString(id: id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenProfile)) { notification in
            if let pubkey = notification.object as? String {
                pendingProfilePubkey = IdentifiableString(id: pubkey)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenWallet)) { _ in
            selectedTab = 2 // Profile tab
            // The tab opens the wallet when it shows; it may not be built yet.
            ProfileTabRequests.shared.openWallet = true
        }
        // Your own profile, opened from a note or a list: the tab, where editing is.
        .onReceive(NotificationCenter.default.publisher(for: .havenShowMyProfileTab)) { _ in
            selectedTab = 2
            pendingProfilePubkey = nil
        }
        .modifier(OpensRelayTab(selectedTab: $selectedTab))
        .modifier(OpensLiveStream())
        // A group link (NVDeepLinkRouter): the group's preview over whatever tab is up.
        .groupPreviewPresenter()
        .modifier(PlayerSheetHost())
        // The Audio sheet (Song / Album / Episode / Yours), from any entry.
        .modifier(AudioPublishSheetHost())
        .modifier(OpensWOTTab(selectedTab: $selectedTab,
                              pendingMentionNoteId: $pendingMentionNoteId,
                              pendingProfilePubkey: $pendingProfilePubkey))
        .modifier(IPadCommandKeys(selectedTab: $selectedTab))
        // Share Portal: review what the share sheet queued (Views/SharePortal).
        .modifier(SharePortalPresenter())
        .sheet(item: $pendingMentionNoteId) { noteId in
            NoteDetailViewWrapper(noteId: noteId.id, onDismiss: { pendingMentionNoteId = nil })
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
        .sheet(item: $pendingProfilePubkey) { pubkey in
            ProfileView(pubkey: pubkey.id, onDismiss: { pendingProfilePubkey = nil })
                .environmentObject(NostrService.shared)
                .environmentObject(ConfigService.shared)
        }
    }
}

extension ContentView {
    /// A notification's post is about to open in the Feed tab: switch there
    /// and drop anything that would cover it.
    /// The widget's Search: global search lives on the WoT page now.
    fileprivate func openWOTSearch() {
        SearchFocusRequest.request()
        selectedTab = 3
        NotificationCenter.default.post(name: .havenFocusSearch, object: nil)
    }

    fileprivate func clearCoversForNotificationNote() {
        guard NotificationOpen.pending != nil else { return }
        selectedTab = 0
        pendingMentionNoteId = nil
        pendingProfilePubkey = nil
    }
}

// MARK: - AppState for iOS

@MainActor
class AppState: ObservableObject {
    static let shared = AppState()
    @Published var isOnboarded = false
    @Published var selectedTab = 0
    private init() {}
}

/// ⌘R, ⌘F, ⌘1-6 and ⌘N from an iPad's hardware keyboard. ⌘R
/// refreshes whatever the showing tab lists (each tab's view answers for
/// itself, keyed by its index); ⌘F goes to Search with the field focused.
/// The Mac binds ⌘R per screen in its toolbars; iOS has no toolbar button
/// to hang it on, so one binding here asks the showing tab instead.
private struct IPadCommandKeys: ViewModifier {
    @Binding var selectedTab: Int
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.background {
            if horizontalSizeClass == .regular {
                Group {
                    Button("Refresh") {
                        NotificationCenter.default.post(name: .havenRefreshTab, object: selectedTab)
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    Button("Search") {
                        // Global search lives on the WoT page: switch there
                        // and open it (a WoT page not built yet takes the
                        // request when it appears).
                        SearchFocusRequest.request()
                        selectedTab = 3
                        NotificationCenter.default.post(name: .havenFocusSearch, object: nil)
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    // The dock's order, left to right, then WoT's other side.
                    // Titled, so holding ⌘ lists them by name.
                    Button("Feed") { selectedTab = 0 }
                        .keyboardShortcut("1", modifiers: .command)
                    Button("Messages") { selectedTab = 1 }
                        .keyboardShortcut("2", modifiers: .command)
                    Button("Profile") { selectedTab = 2 }
                        .keyboardShortcut("3", modifiers: .command)
                    Button("WoT") { showWeb(.trust) }
                        .keyboardShortcut("4", modifiers: .command)
                    Button("Vault") { selectedTab = 4 }
                        .keyboardShortcut("5", modifiers: .command)
                    Button("WoR") { showWeb(.relays) }
                        .keyboardShortcut("6", modifiers: .command)
                    // What the dock's Post button does. A read-only sign-in
                    // can't sign a post, so it does nothing for one.
                    Button("New Post") {
                        guard ConfigService.shared.activeAccountCanSign else { return }
                        // The river has no composer of its own: the Feed's.
                        if selectedTab == 3, WebSideStore.shared.side == .relays { selectedTab = 0 }
                        NotificationCenter.default.post(name: .composeFromTabBar, object: selectedTab)
                    }
                    .keyboardShortcut("n", modifiers: .command)
                }
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }
        }
    }

    private func showWeb(_ side: WebSide) {
        WebSideStore.shared.show(side)
        selectedTab = 3
    }
}

/// Every notification that lands in the Vault tab's relay half switches to it. One modifier
/// rather than a receiver each keeps ContentView's chain inside the type
/// checker's budget.
/// "Open in WoT" from a profile's or a post's globe: the WOT tab, with the
/// sheets this view opened put away (the globe and profiles close themselves).
private struct OpensWOTTab: ViewModifier {
    @Binding var selectedTab: Int
    @Binding var pendingMentionNoteId: IdentifiableString?
    @Binding var pendingProfilePubkey: IdentifiableString?

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .havenOpenWOT)) { _ in
            selectedTab = 3
            pendingMentionNoteId = nil
            pendingProfilePubkey = nil
        }
    }
}

/// A Live now widget tap: the stream's player over whatever tab is up, as
/// Your space's Live now panel opens it.
private struct OpensLiveStream: ViewModifier {
    @State private var playing: LiveStream?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenLiveStream)) { note in
                guard let stream = note.object as? LiveStream else { return }
                if let current = playing, current.id != stream.id {
                    // Swap rather than stack: dismiss, then present the new one.
                    playing = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { playing = stream }
                } else {
                    playing = stream
                }
            }
            .sheet(item: $playing) { stream in
                LiveStreamPlayerView(stream: stream)
                    .environmentObject(NostrService.shared)
                    .environmentObject(ConfigService.shared)
            }
    }
}

private struct OpensRelayTab: ViewModifier {
    @Binding var selectedTab: Int
    @ObservedObject private var tutorialCenter = TutorialCenter.shared

    func body(content: Content) -> some View {
        content
            // Your Vault starts the first time the Vault tab is picked, on
            // either half. Not from VaultView: the tab view builds it while
            // another tab shows, and it would take the slot Feeds needs.
            // Re-checked when a status is saved, like Feeds.
            .task(id: "\(selectedTab).\(tutorialCenter.revision)") {
                if selectedTab == 4 {
                    tutorialCenter.startIfEligible(.vault, account: NostrService.shared.activeHexPubkey)
                }
            }
            // A last card's Next goes to the next tutorial's page: WoT is
            // the WoT tab, Your Vault the Relay tab, Wallet Connect the
            // wallet on Profile, Pocket Relay the relay dashboard on the
            // Relay tab. Replay from Settings lands here too, after its
            // jump to the feed.
            .onChange(of: tutorialCenter.active) { _, active in
                if active == .wot {
                    WebSideStore.shared.show(.trust)
                    selectedTab = 3
                }
                // Your Vault's cards and Pocket Relay's dashboard are on
                // either half, so stay on the one showing.
                if active == .vault || active == .pocketRelay { selectedTab = 4 }
                // Opened once the wallet sheet it came from has closed and
                // the Relay tab is showing. Already open when the dashboard
                // started it, and opening it again does nothing.
                if active == .pocketRelay {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(0.6))
                        NotificationCenter.default.post(name: .openRelayDashboard, object: nil)
                    }
                }
                if active == .walletConnect { selectedTab = 2 }
            }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayLikes)) { _ in showVault(media: false) }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayNotes)) { _ in showVault(media: false) }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayZaps)) { _ in showVault(media: false) }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenRelayFollowers)) { _ in showVault(media: false) }
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenVaultSearch)) { _ in showVault(media: false) }
            // The return pill: the Vault tab on its "Vault" list. A Vault not
            // built yet opens there anyway; one that is hears the list switch
            // once the tab is up.
            .onReceive(NotificationCenter.default.publisher(for: .havenOpenVault)) { _ in
                showVault(media: false)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .havenOpenRelayActivity, object: nil)
                }
            }
    }

    /// The Vault tab, on its relay half or its Media half.
    private func showVault(media: Bool) {
        selectedTab = 4
        VaultSection.shared.showsMedia = media
    }
}
