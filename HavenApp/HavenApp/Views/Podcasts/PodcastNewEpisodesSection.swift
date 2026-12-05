import SwiftUI

/// "New episodes": the latest episodes across your shows, the shows you
/// publish and your follows' Nostr shows, newest first, from what Your
/// shows, OwnPodcastShows and discovery already loaded (no extra reads; RSS
/// shows people only listed aren't fetched).
struct PodcastNewEpisodesSection: View {
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var shows = PodcastNostrShowLoader.shared
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var own = OwnPodcastShows.shared

    /// Episodes taken from each show before merging: enough to fill
    /// "Show all" without walking whole back catalogues.
    private static let perShow = 10

    var body: some View {
        let all = episodes
        if !all.isEmpty {
            let expanded = tabs.isExpanded(.newEpisodes) || !tabs.query.isEmpty
            VStack(alignment: .leading, spacing: 4) {
                PodcastSectionHeader(title: "New episodes", section: .newEpisodes, count: all.count)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(PodcastsPageFilter.capped(all, .newEpisodes, expanded: expanded)) { episode in
                        PodcastNewEpisodeRow(episode: episode) { tabs.open(.episode(episode)) }
                    }
                }
            }
        }
    }

    private var episodes: [PodcastEpisodeRef] {
        var refs: [PodcastEpisodeRef] = []
        for item in store.list.all {
            switch item {
            case .feed(let url):
                guard let feed = feeds.feed(url) else { continue }
                refs += feed.playableEpisodes
                    .sorted { ($0.published ?? .distantPast) > ($1.published ?? .distantPast) }
                    .prefix(Self.perShow)
                    .compactMap { PodcastEpisodeRef(episode: $0, feed: feed, feedURL: url) }
            case .show(let pubkey):
                guard let show = shows.show(pubkey) else { continue }
                refs += show.episodes.sorted { $0.published > $1.published }.prefix(Self.perShow)
                    .compactMap { PodcastEpisodeRef(nostr: $0, show: show) }
            }
        }
        // Your own shows, so what you published plays from here and search.
        for key in own.keys {
            guard let show = shows.show(key) else { continue }
            refs += show.episodes.sorted { $0.published > $1.published }.prefix(Self.perShow)
                .compactMap { PodcastEpisodeRef(nostr: $0, show: show) }
        }
        for show in discovery.result.shows where show.people.ring == .web {
            refs += show.episodes.sorted { $0.published > $1.published }.prefix(Self.perShow)
                .compactMap { PodcastEpisodeRef(nostr: $0, show: show) }
        }
        let query = tabs.query
        return PodcastsPageFilter.newEpisodes(refs).filter {
            PodcastsPageFilter.matches(query: query, [$0.title, $0.showTitle])
        }
    }
}

/// An episode with its show's cover and name: tap to open, button to play.
private struct PodcastNewEpisodeRow: View {
    let episode: PodcastEpisodeRef
    let onOpen: () -> Void
    @ObservedObject private var player = MusicPlayerService.shared

    var body: some View {
        let isCurrent = player.current?.id == episode.playerID
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                MusicArtwork(url: episode.artworkURL, size: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(episode.title)
                        .font(.appSystem(size: 15, weight: .semibold))
                        .foregroundColor(isCurrent ? .accentText : .primary)
                        .lineLimit(2)
                    Text([episode.showTitle, PodcastFormat.line(published: episode.published, duration: episode.duration)]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the episode")

            PodcastPlayButton(episode: episode, size: 30)
        }
        .padding(.vertical, 6)
    }
}
