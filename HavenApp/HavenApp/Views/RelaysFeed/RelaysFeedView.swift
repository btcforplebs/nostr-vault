import SwiftUI

/// The Relays feed (plan §2a): posts from only the relays picked for it on
/// this device, newest first, live. Rows open and act like the main
/// timeline's; quotes and reply parents are looked up on the same relays.
/// Android twin: ui/screens/feed/relays/RelaysFeed.kt.
struct RelaysFeedView<Row: View>: View {
    /// Draws one post the way the main feed does (navigation, actions).
    let row: (FeedNote) -> Row

    @ObservedObject private var store = RelaysFeedStore.shared
    @ObservedObject private var model = RelaysFeedModel.shared
    @ObservedObject private var configService = ConfigService.shared
    @ObservedObject private var feedService = FeedService.shared

    init(@ViewBuilder row: @escaping (FeedNote) -> Row) {
        self.row = row
    }

    var body: some View {
        VStack(spacing: 12) {
            if store.selection.isEmpty {
                emptyState(icon: FeedMode.relays.symbolName, title: "Pick relays to read",
                           message: "This feed shows posts from only the relays you pick, and a post from here goes only to them.",
                           retry: false)
            } else if model.notes.isEmpty && (model.isLoading || model.loadingOlder) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Color.havenPurple)
                    .padding(.vertical, 60)
            } else if model.notes.isEmpty {
                emptyState(icon: "tray", title: "No posts from these relays yet",
                           message: noPostsMessage, retry: true)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(model.notes) { note in
                        row(note).onAppear { model.rowAppeared(note) }
                    }
                    if model.loadingOlder {
                        ProgressView().padding(.vertical, 16)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .onAppear {
            start()
            if store.selection.isEmpty && !store.offeredPicker && configService.activeAccountHexPubkey != "" {
                store.offeredPicker = true
                store.showingPicker = true
            }
        }
        .onDisappear { model.stop() }
        .onReceive(feedService.ownFeedRefresh) { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in model.pruneBlocked() }
        .onChange(of: store.selection) { _, _ in start() }
        .onReceive(TrustPathService.webChanged) { model.trustChanged() }
        .onChange(of: configService.config.globalShowsEveryone) { _, _ in model.trustChanged() }
        .onChange(of: feedService.wotCacheRead) { _, _ in model.trustChanged() }
        .sheet(isPresented: $store.showingPicker) {
            RelayPickerSheet(store: store, model: model) { model.refresh() }
        }
        .modifier(NewPostRefusal())
    }

    private func start() {
        model.start(relays: store.selection.selected)
    }

    /// Every picked relay failed: say so, rather than "nothing yet".
    private var noPostsMessage: String {
        let problems = store.selection.selected.compactMap { model.status[$0]?.label }
        if !problems.isEmpty && problems.count == store.selection.selected.count {
            return "None of the picked relays answered. Check them in Choose relays."
        }
        if configService.config.globalShowsEveryone { return "Nothing came back from them." }
        return "Nothing from people in your Web of Trust came back from them."
    }

    private func emptyState(icon: String, title: String, message: String, retry: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.appSystem(size: 40))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.appSystem(size: 17, weight: .semibold))
            Text(message)
                .font(.appSystem(size: 14))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 16) {
                Button("Choose relays") { store.showingPicker = true }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.havenPurple)
                    .accessibilityIdentifier("relays.choose")
                if retry {
                    Button("Retry") { model.refresh() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity)
    }
}
