import SwiftUI

/// One of your shows (F4 P2-A): its key's safety line, the "someone else is
/// posting as this show" alarm (Tron S4), its episodes, and New episode,
/// Edit and Remove. Remove takes the show off your 10064/10164 only; the
/// key is never deleted here (Tron S6).
struct PodcastManageShowPage: View {
    let show: String
    let onBack: () -> Void

    @ObservedObject private var loader = PodcastNostrShowLoader.shared
    @ObservedObject private var theft = ShowTheftWatch.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var config = ConfigService.shared
    @State private var confirmRemove = false
    @State private var working = false
    @State private var message: String?
    @State private var safe = false

    private var owner: String { config.activeAccountHexPubkey.lowercased() }
    /// The account itself is the show: no show key, so no key safety line
    /// or theft alarm (only the owner's own signer signs it).
    private var asMe: Bool { ShowPublishFlow.isAsMe(show: show, owner: owner) }

    var body: some View {
        let s = loader.show(show)
        let draft = ShowDraftStore.draft(show: show, owner: owner)
        let detailed = loader.hasDetails(show)
        // Setup never finished: a draft of a show not seen out anywhere.
        let unfinished = s == nil || (!detailed && draft != nil && draft?.original == nil)
        VStack(alignment: .leading, spacing: 12) {
            MusicBackButton(action: onBack)
            HStack(alignment: .top, spacing: 12) {
                MusicArtwork(url: (s?.imageURL ?? draft?.image).flatMap(PodcastEpisodeRef.httpURL), size: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(s?.title ?? draft?.title ?? "Your show")
                        .font(.appSystem(size: 22, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(unfinished ? "Not published yet"
                         : detailed ? PodcastCountText.episodes(s?.episodes.count ?? 0)
                         : "Couldn't load this show's details")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
            }
            if !asMe, let line = ShowPublishFlow.theftLine(count: theft.suspects[show]?.count ?? 0, show: s?.title ?? "this show") {
                Label(line, systemImage: "exclamationmark.octagon.fill")
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.red)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.1)))
            }
            if !safe {
                Label("This show's key has no copy off this device yet. Keep one before the show goes out.",
                      systemImage: "exclamationmark.shield")
                    .font(.appSystem(size: 13))
            }
            actions(published: !unfinished)
            if let s, !s.episodes.isEmpty {
                Text("Episodes").font(.appSystem(size: 16, weight: .semibold)).padding(.top, 6)
                // Playable like any show's episodes: the play button plays,
                // the row opens the episode page.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(s.episodes.sorted { $0.published > $1.published }
                        .compactMap { PodcastEpisodeRef(nostr: $0, show: s) }) { episode in
                        PodcastEpisodeRow(episode: episode) { tabs.open(.episode(episode)) }
                        Divider()
                    }
                }
            }
            if let message {
                Text(message).font(.appSystem(size: 13)).foregroundColor(.secondary)
            }
        }
        .task {
            safe = asMe || ShowKeySafetyStore.isSafe(show: show, owner: owner)
            await loader.load(show, force: true)
            if !asMe { await theft.check(show: show) }
        }
        .confirmationDialog(ShowPublishFlow.removeTitle, isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove show", role: .destructive, action: remove)
        } message: {
            Text(asMe ? ShowPublishFlow.removeAsMeBody : ShowPublishFlow.removeBody)
        }
    }

    private func actions(published: Bool) -> some View {
        HStack(spacing: 10) {
            if published {
                Button { AudioPublishSheetState.shared.open(.episode, show: show) } label: { Label("New episode", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!safe)
            }
            Button { tabs.open(.editShow(show)) } label: {
                Label(published ? "Edit" : "Finish setting up", systemImage: "pencil")
            }
            .buttonStyle(.bordered)
            if published {
                Button(role: .destructive) { confirmRemove = true } label: { Label("Remove", systemImage: "minus.circle") }
                    .buttonStyle(.bordered)
                    .disabled(working)
            }
        }
    }

    private func remove() {
        working = true
        message = nil
        // The account whose list this is, taken now: the page follows a switch.
        let owner = owner, asMe = asMe
        Task {
            defer { working = false }
            do {
                let current = try await PodcastPublisher.currentOwnerList(owner)
                _ = try await PodcastPublisher.publishOwnerLists(shows: ShowPublishFlow.removing(show, from: current.shows),
                                                                 replacing: current, owner: owner)
                message = asMe ? "Removed from your list." : "Removed from your list. The key is still on this device."
            } catch {
                message = PodcastShowEditorView.message(error)
            }
        }
    }
}
