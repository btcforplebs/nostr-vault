import SwiftUI

/// "Shows you publish": the active account's own NIP-F4 shows (the show
/// keys this device holds for it) as covers, ending in "+ New show"
/// (F4 P2-A). A show is managed from its own page. A search keeps the ones
/// whose title or summary matches. "Restore show keys from my Vaults" reads
/// the show key backups from this device's and every other Vault's
/// `/private` (`ShowKeyBackup.restore`), for a new device. Android twin
/// `PodcastPublishedShowsSection.kt`.
struct PodcastPublishedShowsSection: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var own = OwnPodcastShows.shared
    @ObservedObject private var loader = PodcastNostrShowLoader.shared
    @ObservedObject private var config = ConfigService.shared
    @State private var restoring = false
    @State private var restoreLine: String?

    var body: some View {
        let matching = own.keys.filter { key in
            tabs.filter.matches([loader.show(key)?.title, loader.show(key)?.summary])
        }
        if tabs.query.isEmpty || !matching.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Shows you publish")
                    .font(.appSystem(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(matching, id: \.self) { key in tile(key) }
                        if tabs.query.isEmpty { newTile }
                    }
                    .padding(.vertical, 2)
                }
                if tabs.query.isEmpty { restoreEntry }
            }
        }
    }

    private func tile(_ key: String) -> some View {
        let show = loader.show(key)
        return MusicCollectionTile(title: show?.title ?? "Your show",
                                   subtitle: show.map { PodcastCountText.episodes($0.episodes.count) } ?? "Not published yet",
                                   art: show?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                   round: false, size: PodcastMyShowsSection.tileSize) {
            tabs.open(.manageShow(key))
        }
        .task { if loader.show(key) == nil { await loader.load(key) } }
    }

    private var restoreEntry: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(restoring ? "Looking in your Vaults…" : "Restore show keys from my Vaults", action: restore)
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.accentText)
                .buttonStyle(.plain)
                .disabled(restoring)
            if let restoreLine {
                Text(restoreLine).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
    }

    private func restore() {
        let owner = config.activeAccountHexPubkey.lowercased()
        guard !owner.isEmpty else { restoreLine = "No account is active."; return }
        restoring = true
        restoreLine = nil
        Task {
            let restored = await ShowKeyBackup.restore(owner: owner)
            await own.refresh()
            restoreLine = ShowKeyRules.restoreSummary(restored.map(\.verdict))
            restoring = false
        }
    }

    private var newTile: some View {
        Button { AudioPublishSheetState.shared.open(.episode, newShow: true) } label: {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: PodcastMyShowsSection.tileSize, height: PodcastMyShowsSection.tileSize)
                    .overlay(Image(systemName: "mic.badge.plus")
                        .font(.appSystem(size: 26, weight: .semibold))
                        .foregroundColor(.accentText))
                Text("New show").font(.appSystem(size: 13, weight: .semibold))
                Text("On Nostr").font(.appSystem(size: 11)).foregroundColor(.secondary)
            }
            .frame(width: PodcastMyShowsSection.tileSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start a new show")
    }
}
