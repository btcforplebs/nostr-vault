import SwiftUI

/// "My shows": the shows in your kind 10054 as one row of covers, ending in
/// "+ Add" (RSS link). The list is private unless "Share my shows" is on
/// (top-right menu; Logen 2026-12-01, call C).
struct PodcastMyShowsSection: View {
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared

    var body: some View {
        let items = visibleItems
        if tabs.query.isEmpty || !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PodcastSectionHeader(title: "My shows", section: .myShows, count: items.count)
                if store.privatePartUnreadable {
                    Label("Some of your shows are private and can't be opened on this device.",
                          systemImage: "lock.trianglebadge.exclamationmark")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    // Not lazy: every cover loads its feed, which also fills New episodes.
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(items) { item in
                            PodcastMyShowTile(item: item)
                        }
                        if tabs.filter.query.isEmpty { addTile }
                    }
                    .padding(.vertical, 2)
                }
                if store.list.isEmpty {
                    Text("Subscribe from any show's page.")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
            }
        }
    }

    /// Subscriptions that match the search, in the chosen order.
    private var visibleItems: [PodcastSubscription] {
        let filter = tabs.filter
        let matched = store.list.all.filter { filter.matches(searchTexts($0)) }
        return filter.sorted(matched, latestShare: { _ in 0 }, newest: newestEpisode)
    }

    private func searchTexts(_ item: PodcastSubscription) -> [String?] {
        switch item {
        case .feed(let url):
            let feed = feeds.feed(url)
            return [feed?.title, feed?.author, PodcastFormat.host(url)]
        case .show(let pubkey):
            let show = shows.show(pubkey)
            return [show?.title, show?.summary]
        }
    }

    private func newestEpisode(_ item: PodcastSubscription) -> Date? {
        switch item {
        case .feed(let url):
            return feeds.feed(url)?.episodes.compactMap(\.published).max()
        case .show(let pubkey):
            return shows.show(pubkey)?.episodes.map(\.published).max()
                .map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }
    }

    private var addTile: some View {
        Button { tabs.open(.addFeed) } label: {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: Self.tileSize, height: Self.tileSize)
                    .overlay(
                        Image(systemName: "plus")
                            .font(.appSystem(size: 26, weight: .semibold))
                            .foregroundColor(.accentText)
                    )
                Text("Add")
                    .font(.appSystem(size: 13, weight: .semibold))
                Text("RSS link")
                    .font(.appSystem(size: 11))
                    .foregroundColor(.secondary)
            }
            .frame(width: Self.tileSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a show by RSS link")
    }

    static let tileSize: CGFloat = 110
}

/// One subscription as a cover, with its title from the feed or show.
private struct PodcastMyShowTile: View {
    let item: PodcastSubscription
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        tile
            .task {
                switch item {
                case .feed(let url): await feeds.load(url)
                case .show(let pubkey): if shows.show(pubkey) == nil { await shows.load(pubkey) }
                }
            }
    }

    @ViewBuilder
    private var tile: some View {
        let open = { tabs.open(.show(PodcastShowRef(item))) }
        switch item {
        case .feed(let url):
            let feed = feeds.feed(url)
            MusicCollectionTile(title: feed?.title ?? PodcastFormat.host(url),
                                subtitle: feed?.author ?? PodcastFormat.host(url),
                                art: feed?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                round: false, size: PodcastMyShowsSection.tileSize, action: open)
        case .show(let pubkey):
            let show = shows.show(pubkey)
            MusicCollectionTile(title: show?.title ?? "Podcast on Nostr",
                                subtitle: show.map { "\($0.episodes.count) episodes" } ?? "Nostr show",
                                art: show?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                round: false, size: PodcastMyShowsSection.tileSize, action: open)
        }
    }
}
