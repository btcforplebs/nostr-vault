import SwiftUI

/// "Shows you publish": the active account's own NIP-F4 shows (the show
/// keys this device holds for it) as covers, ending in "+ New show"
/// (F4 P2-A). A show is managed from its own page.
struct PodcastPublishedShowsSection: View {
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var config = ConfigService.shared
    @ObservedObject private var loader = PodcastNostrShowLoader.shared
    @State private var shows: [String] = []

    var body: some View {
        if tabs.query.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Shows you publish")
                    .font(.appSystem(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(shows, id: \.self) { key in tile(key) }
                        newTile
                    }
                    .padding(.vertical, 2)
                }
            }
            .task(id: config.activeAccountHexPubkey) { reload() }
            .onChange(of: tabs.path) { _, _ in reload() }
        }
    }

    private func reload() {
        let owner = config.activeAccountHexPubkey.lowercased()
        shows = owner.isEmpty ? [] : ShowKeyStore.shows(owner: owner)
    }

    private func tile(_ key: String) -> some View {
        let show = loader.show(key)
        return MusicCollectionTile(title: show?.title ?? "Your show",
                                   subtitle: show.map { "\($0.episodes.count) episodes" } ?? "Not published yet",
                                   art: show?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                   round: false, size: PodcastMyShowsSection.tileSize) {
            tabs.open(.manageShow(key))
        }
        .task { if loader.show(key) == nil { await loader.load(key) } }
    }

    private var newTile: some View {
        Button { tabs.open(.newShow) } label: {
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
