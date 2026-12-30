import SwiftUI
import Combine

struct MenuBarView: View {
    @ObservedObject var configService: ConfigService
    @ObservedObject var relayManager: RelayProcessManager
    #if os(macOS)
    /// The Mac window's shell (macShellLayout) reads nothing off these two, so
    /// it does not observe them: every feed or profile publish used to redraw
    /// the whole window, rail and Your space included. The pages observe what
    /// they show themselves.
    var feedService: FeedService { .shared }
    var nostrService: NostrService { .shared }
    #else
    @ObservedObject var feedService = FeedService.shared
    @ObservedObject var nostrService = NostrService.shared
    #endif
    #if os(macOS)
    /// Starts on the tab the window was opened for (the Go menu, a status
    /// panel button, or the tab kept when it last closed), which onAppear
    /// then consumes. Starting on Relay and switching in onAppear built the
    /// whole Vault Dashboard first on every open: ~2 s of an open on Feed.
    /// A filled-in form on the page asks before the tab changes (MacPageHold).
    @HeldPage var selectedTab: Tab = MacWindow.pendingTab ?? .relay
    #else
    @State var selectedTab: Tab = .feed
    #endif
    @State var settingsPaneRequest: SettingsView.SettingsTab?
    #if os(macOS)
    @Environment(\.openWindow) var openWindow
    #else
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    #endif
    var isPoppedOut: Bool = false

    // Rebuilds the account menu once each account's picture is cached.
    @ObservedObject var accountAvatars = AccountMenuAvatars.shared
    @ObservedObject var unreadStore = AccountUnreadStore.shared
    @State private var showingOwnProfile = false
    @State var showingAccountSwitcher = false
    #if os(macOS)
    /// The new post being written (`newPost`), and where it goes.
    @State var composing: ComposeContext?
    /// The DM inbox is a sheet on this view, not on ProfileView, for the same
    /// reason iOS presents it from ContentView: a notification route has to be
    /// able to open it without depending on which tab happens to be mounted.
    /// macOS has no navigation stack around the feed and vault, so a
    /// `NavigationLink(value:)` inside a note row has nothing to push onto and the
    /// click is swallowed — quoted notes and parent previews did nothing at all.
    /// Publishing a selection here gives every one of those rows the same single
    /// path the iPad two-pane layout already uses, resolved to a sheet below.
    @StateObject var noteSelection = NoteDetailSelection()
    /// The window is wide enough for an opened note to sit beside the list
    /// (`MacShellLayout.threadBeside`): then it is a column, not a sheet.
    @State var macThreadBeside = false
    /// "Your space", the right-hand column. Kept across launches.
    @AppStorage("mac.shell.showsSpace") var macShowsSpace = true
    #endif

    @State var activeHex: String = ConfigService.shared.activeAccountHexPubkey

    private var usesSidebarLayout: Bool {
        #if os(macOS)
        return isPoppedOut
        #else
        return horizontalSizeClass == .regular
        #endif
    }

    var isOwner: Bool {
        configService.config.activeAccountNpub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    
    var hasMultipleAccounts: Bool {
        configService.allAccountNpubs.count > 1
    }
    
    enum Tab {
        case feed
        /// The DM inbox and its Requests tray (took Search's place, Logen 2026-12-02).
        case messages
        case media
        /// Saved custom emoji sets (EmojiVaultView). The iPhone has it as a Vault page.
        case emoji
        case profile
        case relay
        case notes
        case settings
        /// The Web of Trust globe and its other side, the relay river
        /// (WebTabView). Mac window only: the iPad has its own tab.
        case wot
    }
    
    var body: some View {
        ZStack {
            Group {
                if isPoppedOut || usesSidebarLayout {
                    sidebarLayout
                } else {
                    tabBarLayout
                }
            }
            .disabled(relayManager.isImporting) // Disable interaction when importing
            // In a group voice room: the capsule stays on every tab (group audio G3).
            .safeAreaInset(edge: .bottom, spacing: 0) {
                GroupVoiceInRoomBar().environmentObject(nostrService)
                    .frame(maxWidth: 460)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
            #if os(macOS)
            // Keyboard shortcuts live in the app menus (MacAppCommands), not in
            // hidden buttons: those showed in no menu and only worked while
            // this window had focus. The Go menu raises this window and lands
            // here. (On this inner Group: the body's own modifier chain is at
            // the type-checker's limit.)
            .onReceive(NotificationCenter.default.publisher(for: .havenSelectMainTab)) { _ in
                if let tab = MacWindow.consumePendingTab() { selectedTab = tab }
            }
            #endif

            importOverlay

            processKillAlertOverlay
        }
        .overlay(alignment: .top) {
            PillLaneStack()
                .padding(.top, 4)
        }
        .overlay { ZapFlightStage() }
        .hashtagLinks()
        #if os(macOS)
        // Profiles are not observed here (see `nostrService`): listen for the
        // account pictures alone, and for the account list itself.
        .onReceive(nostrService.$profiles
            .map { AccountMenuAvatars.pictureURLs(npubs: ConfigService.shared.allAccountNpubs, profiles: $0) }
            .removeDuplicates()) { urls in
            accountAvatars.prefetch(urls)
        }
        .task(id: configService.allAccountNpubs) {
            accountAvatars.prefetch(AccountMenuAvatars.pictureURLs(npubs: configService.allAccountNpubs, profiles: nostrService.profiles))
        }
        #else
        .task(id: AccountMenuAvatars.pictureURLs(npubs: configService.allAccountNpubs, profiles: nostrService.profiles)) {
            accountAvatars.prefetch(AccountMenuAvatars.pictureURLs(npubs: configService.allAccountNpubs, profiles: nostrService.profiles))
        }
        #endif
        #if os(macOS)
        .environment(\.noteDetailSelection, noteSelection)
        .sheet(isPresented: Binding(
            get: { !noteSelection.isEmpty && !macThreadBeside },
            // Only a sheet that was showing clears the note: the binding also
            // goes false when the note moves into its own column.
            set: { if !$0 && !macThreadBeside { noteSelection.clear() } }
        )) {
            Group {
                if let note = noteSelection.note {
                    NavigationStack {
                        NoteDetailView(note: note)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { noteSelection.clear() }
                                        .keyboardShortcut(.cancelAction)
                                }
                            }
                    }
                } else if let noteId = noteSelection.noteId {
                    NoteDetailViewWrapper(noteId: noteId, onDismiss: { noteSelection.clear() })
                }
            }
            .environmentObject(nostrService)
            .environmentObject(configService)
            .frame(minWidth: 560, minHeight: 620)
        }
        .modifier(AudioPublishSheetHost())
        .sheet(item: $composing) { post in
            ComposeView(onDismiss: { composing = nil }, targetRelays: post.targetRelays)
                .environmentObject(nostrService)
                .environmentObject(configService)
        }
        #if os(macOS)
        // Edit on the countdown pill (shown on every tab) reopens the post in
        // Feed's composer: go to Feed, which takes the request when it
        // appears. On another tab the post was cancelled and nothing opened.
        // onReceive, not an observed object: the manager publishes on every
        // countdown tick, and the whole window needn't redraw for that.
        .onReceive(PendingPostManager.shared.$editRequest.map { $0?.id }.removeDuplicates()) { id in
            if PendingPostEdit.switchesToFeed(hasRequest: id != nil, onFeed: selectedTab == .feed) {
                selectedTab = .feed
            }
        }
        #endif
        // Your own profile, opened from a note or a list: the tab, where editing is.
        .onReceive(NotificationCenter.default.publisher(for: .havenShowMyProfileTab)) { _ in
            selectedTab = .profile
        }
        // Notification taps: LocalNotificationService posts these on both platforms,
        // but until now only iOS listened, so clicking a zap, reaction or repost
        // notification on macOS did nothing at all.
        // Every Vault page request, the Vault list included (V-A3: the pill
        // and the globe's "N bounced" did nothing on Mac).
        .onReceive(Publishers.MergeMany(VaultOpenRequests.names.map { NotificationCenter.default.publisher(for: $0) })) { _ in
            selectedTab = .notes
        }
        .modifier(OnOpenBookmarksMode { selectedTab = .notes })
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenMentions)) { notification in
            selectedTab = .feed
            if let eventId = notification.object as? String {
                noteSelection.select(id: eventId)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenDMInbox)) { note in
            selectedTab = .messages
            DMInboxRoute.shared.open(note.object as? String)
        }
        .onReceive(NotificationCenter.default.publisher(for: .composeFromTabBar)) { note in
            // Clear the pending-compose flag before the account guard, not
            // after: the window is on screen if this fires, so `onAppear` will
            // not run again to consume it.
            guard (note.object as? Int) == 1 else { return }
            MacWindow.pendingCompose = false
            // The only listener for object == 1, so ⌘N works app-wide.
            guard configService.activeAccountCanSign else { return }
            newPost()
        }
        .onAppear {
            DMService.shared.startListening()
            GroupService.shared.start()
            #if os(macOS)
            MacWindow.isMainWindowMounted = true
            MacWindow.openWindowAction = openWindow
            // Run in background: the window's services come back with it.
            BackgroundMode.shared.mainWindowOpened()
            // The status panel asks for a composer by setting this before the
            // window exists; this is the first moment a receiver could hear it.
            if MacWindow.consumePendingCompose(), configService.activeAccountCanSign {
                newPost()
            }
            if let tab = MacWindow.consumePendingTab() { selectedTab = tab }
            // A notification tapped while this window did not exist left its
            // route here rather than posting it to nobody. Replayed as a post,
            // not as direct state, so a tap takes the same path either way —
            // one main-queue hop so this view's own receivers are subscribed.
            if let route = MacWindow.consumePendingRoute() {
                DispatchQueue.main.async {
                    LocalNotificationService.navigate(type: route.type, id: route.id, npub: route.npub,
                                                       carried: route.carried)
                }
            }
            #endif
        }
        .onDisappear {
            #if os(macOS)
            MacWindow.isMainWindowMounted = false
            MacWindow.keepTab(selectedTab)
            // The pills went with the window: file the ones still up.
            RelayActivityNotificationManager.shared.hostLost()
            // Run in background: let the window's services go with it.
            BackgroundMode.shared.mainWindowClosed()
            #endif
        }
        // Service pausing/resuming on focus change is owned by
        // AppDelegate.startFocusLifecycleObservers(); this view is mounted only
        // by the window scene, so it is the wrong owner for app-wide lifecycle.
        //
        // The 60s "reset to the relay tab on resign" timer that used to live here
        // is gone too. It was written for the menu bar dropdown, where returning
        // to a status view after you look away is reasonable. That surface is now
        // MenuBarStatusView and never used this timer. What was left was a window
        // that silently threw away your tab if you spent a minute in another app —
        // switch to Safari, come back, and Notes or Feed had become Relay.
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenFeedRelaySettings)) { _ in
            settingsPaneRequest = .relays
            selectedTab = .settings
        }
        .onReceive(NotificationCenter.default.publisher(for: .havenOpenSettings)) { _ in
            selectedTab = .settings
        }
        #endif
        .onReceive(ConfigService.shared.$activeAccountHexPubkey) { newHex in
            if activeHex != newHex {
                activeHex = newHex
            }
        }
    }
    
}
