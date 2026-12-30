import SwiftUI

/// The Groups feed: one group relay's own notes, pictures, live video and
/// voice rooms. Rows open and act like the main timeline's. Saved posts show
/// first; loading rows stand in only when there are none.
struct GroupsFeedView<Row: View, Grid: View, TrustItems: View>: View {
    let isAtTop: Bool
    /// Draws one post the way the main feed does.
    @ViewBuilder let row: (FeedNote) -> Row
    /// Draws the pictures the way the Media feed does.
    @ViewBuilder let grid: ([FeedNote]) -> Grid
    @ViewBuilder let trustItems: () -> TrustItems
    /// Asks first, as the shield's Everyone does.
    let showEveryone: () -> Void

    @ObservedObject private var store = GroupsFeedStore.shared
    @ObservedObject private var model = GroupsFeedModel.shared
    @ObservedObject private var configService = ConfigService.shared
    @ObservedObject private var feedService = FeedService.shared

    /// What the posts on screen are read for: a change starts over.
    private struct Source: Equatable {
        let account: String
        let relay: String?
        let address: String?
    }

    private var source: Source {
        Source(account: configService.activeAccountHexPubkey, relay: store.page.relay?.url, address: store.page.address)
    }

    var body: some View {
        following
            .task(id: store.page.relays) { await GroupsFeedRelayIcons.shared.load(store.page.relays.compactMap(\.icon)) }
            .onReceive(feedService.ownFeedRefresh) { model.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in model.pruneBlocked() }
            .onReceive(TrustPathService.webChanged) { model.regate() }
            .onChange(of: configService.config.globalShowsEveryone) { _, _ in model.regate() }
            .onChange(of: feedService.wotCacheRead) { _, _ in model.regate() }
            .modifier(GroupsFeedSheets())
            .modifier(GroupsFeedPostRefusal())
    }

    /// What is open, and the posts that go with it. Apart from `body`: one
    /// chain of all of these is too much for the compiler.
    private var following: some View {
        layout
            .onAppear {
                store.refresh()
                open()
            }
            .onDisappear { model.leave() }
            .onChange(of: source) { old, new in
                open()
                if old.relay != new.relay { NotificationCenter.default.post(name: NSNotification.Name("ScrollToTop"), object: nil) }
            }
            .onChange(of: store.page.spot, initial: true) { _, spot in model.showing(media: spot == .tab(.media)) }
            .onChange(of: isAtTop, initial: true) { _, top in model.isAtTop(top) }
            .onChange(of: model.phase) { _, _ in checkServices() }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            if store.page.relay != nil {
                GroupsFeedRow(trustItems: trustItems)
                content
            } else if store.page.isKnown {
                GroupsFeedMessage(icon: "person.3", title: "No groups yet",
                                  message: "Join a group, and what its relay has shows here: notes, pictures, live video and voice rooms.",
                                  button: "Join or add a relay") { GroupsFeedSheet.shared.isJoining = true }
            } else {
                loadingRows
            }
        }
    }

    private func open() {
        guard let relay = store.page.relay?.url, let address = store.page.address else { return }
        store.opened()
        model.start(relay: relay, address: address, account: configService.activeAccountHexPubkey)
        checkServices()
    }

    /// Once the relay answered.
    private func checkServices() {
        if model.phase == .ready || model.phase == .chatsOnly { store.checkServices() }
    }

    // MARK: - What is open

    @ViewBuilder
    private var content: some View {
        if store.page.spot == .tab(.voice) {
            GroupsFeedVoiceView()
        } else if model.phase == .neverConnect {
            GroupsFeedMessage(icon: "hand.raised", title: "This relay is on Never Connect",
                              message: "Nothing is read from it. Take it off the list in Settings, under Relays, to see its posts.")
        } else if store.page.spot == .tab(.live) {
            GroupsFeedLiveView()
        } else if store.page.address != model.address {
            // For one draw, between picking a relay and its posts.
            loadingRows
        } else if model.phase == .chatsOnly {
            GroupsFeedMessage(icon: "bubble.left.and.bubble.right", title: "Only group chats here",
                              message: "This relay keeps no other posts. Its chats are in Messages.", button: "Open its chats") {
                if let relay = store.page.relay?.url { RelayChatsVisit.open(relay: relay) }
            }
        } else if store.page.spot == .tab(.media) {
            posts(model.media, empty: "No pictures yet") { grid(model.media) }
        } else {
            posts(model.notes, empty: "No posts yet") {
                LazyVStack(spacing: 12) {
                    ForEach(model.notes) { note in
                        row(note).onAppear { model.rowAppeared(note.id, in: model.notes) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func posts<List: View>(_ list: [FeedNote], empty title: String, @ViewBuilder content: () -> List) -> some View {
        if !list.isEmpty {
            content()
            if model.loadingOlder { ProgressView().padding(.vertical, 16) }
        } else if case .failed(let why) = model.phase {
            GroupsFeedMessage(icon: "wifi.slash", title: "Couldn't load this relay", message: Self.why(why), button: "Try again") {
                model.reload()
            }
        } else if model.phase == .loading || model.loadingOlder {
            loadingRows
        } else if model.onlyHidden {
            GroupsFeedMessage(icon: "checkmark.shield", title: "Nothing from your Web of Trust",
                              message: "This relay has posts, but only from people outside it.",
                              button: "Show everyone", action: showEveryone)
        } else {
            GroupsFeedMessage(icon: "tray", title: title, message: "Nothing on this relay so far. New posts show here as they come in.")
        }
    }

    private static func why(_ status: RelayReadStatus) -> String {
        switch status {
        case .needsSignIn: return "It only shows its posts to its members."
        case .refused: return "The relay didn't want to share its posts."
        case .ok, .failed, .noAnswer: return "It isn't answering right now. The app keeps trying."
        }
    }

    private var loadingRows: some View {
        VStack(spacing: 12) {
            ForEach(0..<5, id: \.self) { _ in FeedNoteSkeletonRow().padding(.horizontal, 16) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// Joining, and creating a group from there.
private struct GroupsFeedSheets: ViewModifier {
    @ObservedObject private var sheet = GroupsFeedSheet.shared
    /// Create was picked: its sheet comes up once the join sheet is down.
    @State private var createsNext = false
    @State private var isCreating = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $sheet.isJoining, onDismiss: {
                guard createsNext else { return }
                createsNext = false
                isCreating = true
            }) {
                GroupJoinSheet(onJoined: { GroupsFeedVisit.open(relay: $0.relayURL) },
                               onRelay: { RelayChatsVisit.open(relay: $0) },
                               onCreate: {
                                   createsNext = true
                                   sheet.isJoining = false
                               })
                    .environmentObject(NostrService.shared)
                    .environmentObject(ConfigService.shared)
                    #if os(macOS)
                    .frame(minWidth: 420, minHeight: 360)
                    #endif
            }
            .sheet(isPresented: $isCreating) {
                GroupCreateSheet { GroupsFeedVisit.open(relay: $0.relayURL) }
                    .environmentObject(NostrService.shared)
                    .environmentObject(ConfigService.shared)
                    #if os(macOS)
                    .frame(minWidth: 440, minHeight: 520)
                    #endif
            }
    }
}

/// A feed with nothing to list says why, and what to do about it.
struct GroupsFeedMessage: View {
    let icon: String
    let title: String
    let message: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.appSystem(size: 38))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.appSystem(size: 17, weight: .semibold))
            Text(message)
                .font(.appSystem(size: 14))
                .foregroundColor(.secondary)
            if let button {
                Button(button, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(Color.havenPurple)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 40)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
    }
}
