import SwiftUI

/// Discovery's three shelves, from B5 (WoT gate already applied), laid out
/// like Music (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2):
/// "Shared by your follows" (`ring == .web`, square covers, "Show all N"
/// opens the full list), "Podcasters to follow" (round people row) and "New
/// shows to try" (`ring == .circle`). Rows stay in discovery's Most-shared
/// order; the search filters them.
struct PodcastFollowsSection: View {
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            let result = discovery.result
            let all = PodcastsPageFilter.merged(shows: result.shows, feeds: result.feeds)
            let rows = all.filter { tabs.filter.matches(searchTexts($0)) }
            let split = PodcastsPageFilter.split(rows)
            if all.isEmpty {
                if tabs.query.isEmpty { emptyLine }
                PodcastBoostedSection()
            } else {
                followsShelf(split.follows)
                PodcastBoostedSection()
                if tabs.query.isEmpty { PodcastPeopleShelf(rows: all) }
                if !split.newShows.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        PodcastSectionHeader(title: "New shows to try", section: .newShows, count: split.newShows.count)
                        PodcastDiscoveryShelf(rows: split.newShows, size: 120)
                    }
                }
                if !tabs.query.isEmpty, rows.isEmpty, noMyShowMatches {
                    Text("No shows match “\(tabs.query)”.")
                        .font(.appSystem(size: 14))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
            if discovery.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
            }
        }
        .task { discovery.loadIfNeeded() }
        .onChange(of: discovery.result) { _, result in fetchNames(result) }
        .onAppear { fetchNames(discovery.result) }
    }

    /// Covers in a row; "Show all" swaps them for the full list.
    @ViewBuilder
    private func followsShelf(_ rows: [PodcastDiscoveryRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PodcastSectionHeader(title: "Shared by your follows", section: .follows, count: rows.count)
                if tabs.isExpanded(.follows) && tabs.query.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { row in PodcastDiscoveryListRow(row: row) }
                    }
                } else {
                    let shown = tabs.query.isEmpty ? PodcastsPageFilter.capped(rows, .follows, expanded: false) : rows
                    PodcastDiscoveryShelf(rows: shown, size: 130)
                }
            }
        }
    }

    /// The search found nothing in Your shows either, so one line says so.
    private var noMyShowMatches: Bool {
        PodcastSubscriptionStore.shared.list.all.allSatisfy { item in
            switch item {
            case .feed(let url):
                let feed = feeds.feed(url)
                return !tabs.filter.matches([feed?.title, feed?.author, PodcastFormat.host(url)])
            case .show(let pubkey):
                let show = PodcastNostrShowLoader.shared.show(pubkey)
                return !tabs.filter.matches([show?.title, show?.summary])
            }
        }
    }

    private func searchTexts(_ row: PodcastDiscoveryRow) -> [String?] {
        switch row {
        case .show(let show):
            let hosts = show.hosts.map { nostr.profiles[$0]?.bestName }
            return [show.title, show.summary] + hosts
        case .feed(let feed):
            let parsed = feeds.feed(feed.url)
            return [parsed?.title, parsed?.author, PodcastFormat.host(feed.url)]
        }
    }

    private var emptyLine: some View {
        Text(discovery.isLoading ? "Looking for shows…" : "Shows the people you follow share appear here.")
            .font(.appSystem(size: 13))
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
    }

    private func fetchNames(_ result: PodcastDiscoveryResult) {
        let people = result.shows.compactMap(\.people.pubkeys.first)
            + result.feeds.compactMap(\.people.pubkeys.first)
            + result.shows.flatMap(\.hosts)
        let missing = Set(people).filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
    }
}

/// Discovered shows as square covers in a sideways row, like Top albums.
private struct PodcastDiscoveryShelf: View {
    let rows: [PodcastDiscoveryRow]
    let size: CGFloat

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(rows) { row in PodcastDiscoveryTile(row: row, size: size) }
            }
            .padding(.vertical, 2)
        }
    }
}

/// One show as a cover: title, and who shared it. A feed's title and cover
/// come from the feed itself, fetched as the tile appears; a feed whose
/// publisher asked apps not to list it (`itunes:block`) is left out.
private struct PodcastDiscoveryTile: View {
    let row: PodcastDiscoveryRow
    let size: CGFloat
    @ObservedObject private var loader = PodcastFeedLoader.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        switch row {
        case .show(let show):
            MusicCollectionTile(title: show.title ?? "Podcast on Nostr",
                                subtitle: PodcastPeopleLine.names(show.people),
                                art: show.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                round: false, size: size) { tabs.open(.show(.nostr(show.pubkey))) }
        case .feed(let feed):
            let parsed = loader.feed(feed.url)
            if parsed?.isBlocked != true {
                MusicCollectionTile(title: parsed?.title.nonEmpty ?? PodcastFormat.host(feed.url),
                                    subtitle: PodcastPeopleLine.names(feed.people),
                                    art: parsed?.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                    round: false, size: size) { tabs.open(.show(.feed(feed.url))) }
                    .task { await loader.load(feed.url, publicOnly: true) }
            }
        }
    }
}

/// One show in the full "Shared by your follows" list.
private struct PodcastDiscoveryListRow: View {
    let row: PodcastDiscoveryRow
    @ObservedObject private var loader = PodcastFeedLoader.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        switch row {
        case .show(let show):
            Button { tabs.open(.show(.nostr(show.pubkey))) } label: {
                PodcastShowRow(title: show.title ?? "Podcast on Nostr",
                               subtitle: PodcastPeopleLine.text(show.people, verb: "Shared"),
                               art: show.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                               badge: "Nostr")
            }
            .buttonStyle(.plain)
        case .feed(let feed):
            let parsed = loader.feed(feed.url)
            if parsed?.isBlocked != true {
                Button { tabs.open(.show(.feed(feed.url))) } label: {
                    PodcastShowRow(title: parsed?.title.nonEmpty ?? PodcastFormat.host(feed.url),
                                   subtitle: PodcastPeopleLine.text(feed.people,
                                                                    verb: feed.sources.contains(.favorites) ? "Listed" : "Linked"),
                                   art: parsed?.imageURL.flatMap(PodcastEpisodeRef.httpURL))
                }
                .buttonStyle(.plain)
                .task { await loader.load(feed.url, publicOnly: true) }
            }
        }
    }
}

extension String {
    /// Nil for an empty or blank string.
    fileprivate var nonEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
