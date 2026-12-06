import SwiftUI

/// "Boosted by people you follow": episodes (or shows) your follows boosted
/// in the last 30 days, from their zap receipts and Fountain-style notes
/// (`PodcastBoosts`; RESEARCH/NV_PODCAST_BOOSTED_BY_FOLLOWS_2026_12_06.md).
/// Read-only: no boost button here. A tile opens the episode when a feed on
/// the device has it, else the show, else (only on tap) the link the boost
/// named. Hidden when empty; the search filters it like the other shelves.
/// Android twin: a shelf in `PodcastsHomePage.kt`.
struct PodcastBoostedSection: View {
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var loader = PodcastFeedLoader.shared
    @ObservedObject private var nostr = NostrService.shared

    var body: some View {
        let items = discovery.result.boosts.map { PodcastBoostItem(boost: $0, target: resolve($0)) }
        let rows = items.filter { tabs.filter.matches([$0.title, $0.showTitle, booster($0.boost)]) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PodcastSectionHeader(title: "Boosted by people you follow", section: .boosted, count: rows.count)
                if tabs.isExpanded(.boosted) && tabs.query.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { item in
                            Button { open(item) } label: {
                                PodcastShowRow(title: item.title, subtitle: line(item.boost), art: item.art)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(item.hint)
                        }
                    }
                } else {
                    let shown = tabs.query.isEmpty ? PodcastsPageFilter.capped(rows, .boosted, expanded: false) : rows
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(shown) { item in
                                MusicCollectionTile(title: item.title, subtitle: line(item.boost), art: item.art,
                                                    round: false, size: 130) { open(item) }
                                    .accessibilityHint(item.hint)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .onAppear { fetchNames(rows) }
        }
    }

    /// Every feed already parsed on the device, by the URL it opens with.
    private func resolve(_ boost: PodcastBoost) -> PodcastBoostTarget {
        var feeds: [String: PodcastFeed] = [:]
        for (key, state) in loader.states {
            if case .loaded(let feed) = state { feeds[feed.feedURL ?? key] = feed }
        }
        return PodcastBoostTarget.resolve(boost, feeds: feeds, nostrShows: discovery.result.shows)
    }

    private func booster(_ boost: PodcastBoost) -> String? {
        boost.people.first.flatMap { nostr.profiles[$0]?.bestName }
    }

    /// Logen's wording: "Boosted by Henrik", "Boosted by Henrik + 2".
    private func line(_ boost: PodcastBoost) -> String {
        PodcastBoost.line(firstName: booster(boost) ?? "someone", count: boost.people.count)
    }

    private func open(_ item: PodcastBoostItem) {
        switch item.target {
        case .episode(let url, let episode, let feed):
            if let ref = PodcastEpisodeRef(episode: episode, feed: feed, feedURL: url) {
                tabs.open(.episode(ref))
            } else {
                tabs.open(.show(.feed(url)))
            }
        case .show(let url, _):
            tabs.open(.show(.feed(url)))
        case .nostrEpisode(let episode, let show):
            if let ref = PodcastEpisodeRef(nostr: episode, show: show) {
                tabs.open(.episode(ref))
            } else {
                tabs.open(.show(.nostr(show.pubkey)))
            }
        case .unresolved:
            if let hint = item.boost.hint, let url = PodcastEpisodeRef.httpURL(hint) { PlatformURL.openLink(url) }
        }
    }

    private func fetchNames(_ rows: [PodcastBoostItem]) {
        let missing = Set(rows.compactMap(\.boost.people.first)).filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
    }
}

/// One tile: the boost and what it opens, with the title and cover to show.
private struct PodcastBoostItem: Identifiable {
    let boost: PodcastBoost
    let target: PodcastBoostTarget

    var id: String { boost.id }

    var title: String {
        switch target {
        case .episode(_, let episode, _): return episode.title.isEmpty ? "Untitled episode" : episode.title
        case .show(_, let feed): return feed.title.isEmpty ? "Podcast" : feed.title
        case .nostrEpisode(let episode, _): return episode.title.isEmpty ? "Untitled episode" : episode.title
        case .unresolved:
            let host = boost.hint.flatMap { URL(string: $0)?.host }
            let what: String = { if case .show = boost.podcastID { return "Show" }; return "Episode" }()
            return host.map { "\(what) on \($0.replacingOccurrences(of: "www.", with: ""))" } ?? "Podcast \(what.lowercased())"
        }
    }

    var showTitle: String? {
        switch target {
        case .episode(_, _, let feed), .show(_, let feed): return feed.title
        case .nostrEpisode(_, let show): return show.title
        case .unresolved: return nil
        }
    }

    var art: URL? {
        switch target {
        case .episode(_, let episode, let feed): return (episode.imageURL ?? feed.imageURL).flatMap(PodcastEpisodeRef.httpURL)
        case .show(_, let feed): return feed.imageURL.flatMap(PodcastEpisodeRef.httpURL)
        case .nostrEpisode(let episode, let show): return (episode.imageURL ?? show.imageURL).flatMap(PodcastEpisodeRef.httpURL)
        case .unresolved: return nil
        }
    }

    var hint: String {
        switch target {
        case .episode: return "Opens the episode"
        case .show: return "Opens the show"
        case .nostrEpisode: return "Opens the episode"
        case .unresolved: return boost.hint == nil ? "Not on this device yet" : "Opens the link in the browser"
        }
    }
}
