import SwiftUI

/// Discovery's sections, from B5 (WoT gate already applied): "From your
/// follows" (`ring == .web`), "Hop 2" (`ring == .circle`) and "Mentioned",
/// each capped with "Show all", filtered by the search and ordered by Sort.
/// Feeds people listed show their own title and cover once fetched;
/// episodes people only mentioned (usually Fountain notes, no audio link on
/// Nostr) link out.
struct PodcastFollowsSection: View {
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var nostr = NostrService.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let result = discovery.result
            let filter = tabs.filter
            if result.isEmpty {
                if filter.query.isEmpty { emptyState }
            } else {
                let rows = PodcastsPageFilter.merged(shows: result.shows, feeds: result.feeds)
                    .filter { filter.matches(searchTexts($0)) }
                let split = PodcastsPageFilter.split(rows)
                if filter.isVisible(.follows) {
                    rowsSection("From your follows", nil, .follows, sorted(split.follows))
                }
                if filter.isVisible(.hop2) {
                    rowsSection("Hop 2", "People your follows follow", .hop2, sorted(split.hop2))
                }
                if filter.isVisible(.mentioned) {
                    let mentions = result.mentions.filter {
                        filter.matches([$0.hint.flatMap { URL(string: $0)?.host }, $0.hint])
                    }
                    if !mentions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            PodcastSectionHeader(title: "Mentioned", section: .mentioned, count: mentions.count)
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(PodcastsPageFilter.capped(mentions, .mentioned, expanded: expanded(.mentioned))) { mention in
                                    PodcastMentionRow(mention: mention)
                                }
                            }
                        }
                    }
                }
                if !filter.query.isEmpty, rows.isEmpty, noMyShowMatches {
                    Text("No shows match “\(filter.query)”.")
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

    @ViewBuilder
    private func rowsSection(_ title: String, _ caption: String?, _ section: PodcastsPageSection,
                             _ rows: [PodcastDiscoveryRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                PodcastSectionHeader(title: title, caption: caption, section: section, count: rows.count)
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(PodcastsPageFilter.capped(rows, section, expanded: expanded(section))) { row in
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
                            PodcastDiscoveredFeedRow(feed: feed)
                        }
                    }
                }
            }
        }
    }

    /// "Show all" is on, or a search is showing every match.
    private func expanded(_ section: PodcastsPageSection) -> Bool {
        tabs.isExpanded(section) || !tabs.query.isEmpty
    }

    /// The search found nothing in My shows either, so one line says so.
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

    private func sorted(_ rows: [PodcastDiscoveryRow]) -> [PodcastDiscoveryRow] {
        tabs.filter.sorted(rows, latestShare: { $0.people.latest }, newest: newestEpisode)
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

    /// Known without a fetch: a Nostr show's episodes, or a feed already loaded.
    private func newestEpisode(_ row: PodcastDiscoveryRow) -> Date? {
        switch row {
        case .show(let show):
            return show.episodes.map(\.published).max().map { Date(timeIntervalSince1970: TimeInterval($0)) }
        case .feed(let feed):
            return feeds.feed(feed.url)?.episodes.compactMap(\.published).max()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "mic")
                .font(.appSystem(size: 30, weight: .semibold))
                .foregroundColor(.secondary)
            Text(discovery.isLoading ? "Looking for shows…" : "No shows yet")
                .font(.appSystem(size: 16, weight: .semibold))
            Text("Shows people you follow list, publish or talk about on Nostr appear here.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func fetchNames(_ result: PodcastDiscoveryResult) {
        let people = result.shows.compactMap(\.people.pubkeys.first)
            + result.feeds.compactMap(\.people.pubkeys.first)
            + result.mentions.compactMap(\.people.pubkeys.first)
            + result.shows.flatMap(\.hosts)
        let missing = Set(people).filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
    }
}

/// An RSS feed someone listed or linked. Its title and cover come from the
/// feed itself, fetched as the row appears; a feed whose publisher asked
/// apps not to list it (`itunes:block`) is left out.
private struct PodcastDiscoveredFeedRow: View {
    let feed: DiscoveredPodcastFeed
    @ObservedObject private var loader = PodcastFeedLoader.shared
    @ObservedObject private var tabs = PodcastsTabState.shared

    var body: some View {
        let parsed = loader.feed(feed.url)
        if parsed?.isBlocked != true {
            Button { tabs.open(.show(.feed(feed.url))) } label: {
                PodcastShowRow(title: parsed?.title.nonEmpty ?? PodcastFormat.host(feed.url),
                               subtitle: PodcastPeopleLine.text(feed.people,
                                                                verb: feed.sources.contains(.favorites) ? "Listed" : "Linked"),
                               art: parsed?.imageURL.flatMap(PodcastEpisodeRef.httpURL))
            }
            .buttonStyle(.plain)
            .task { await loader.load(feed.url) }
        }
    }
}

/// An episode or show people mentioned with NIP-73 tags. There's usually no
/// audio link on Nostr for it (design §6), so the row opens its web page.
private struct PodcastMentionRow: View {
    let mention: PodcastMention

    var body: some View {
        let link = mention.hint.flatMap(PodcastEpisodeRef.httpURL)
        Button {
            if let link { PlatformURL.openLink(link) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mention.podcastID.kind == PodcastID.episode("").kind ? "waveform" : "mic")
                    .font(.appSystem(size: 18, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(link?.host ?? (mention.podcastID.kind == PodcastID.episode("").kind ? "An episode" : "A show"))
                        .font(.appSystem(size: 15, weight: .semibold))
                        .lineLimit(1)
                    Text(PodcastPeopleLine.text(mention.people, verb: "Mentioned"))
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if link != nil {
                    Image(systemName: "arrow.up.right")
                        .font(.appSystem(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(link == nil)
    }
}

extension String {
    /// Nil for an empty or blank string.
    fileprivate var nonEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
