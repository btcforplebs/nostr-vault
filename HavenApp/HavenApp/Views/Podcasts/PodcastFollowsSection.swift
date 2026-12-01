import SwiftUI

/// "From your follows": shows your follows and Hop 2 list, publish and talk
/// about, from B5's discovery (WoT gate already applied). Feeds people
/// listed show their own title and cover once fetched; episodes people only
/// mentioned (usually Fountain notes, no audio link on Nostr) link out.
struct PodcastFollowsSection: View {
    @ObservedObject private var discovery = PodcastDiscovery.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var nostr = NostrService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let result = discovery.result
            if result.isEmpty {
                emptyState
            } else {
                if !result.shows.isEmpty || !result.feeds.isEmpty {
                    MusicSectionHeader(title: "Shows") { EmptyView() }
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(result.shows) { show in
                            Button { tabs.open(.show(.nostr(show.pubkey))) } label: {
                                PodcastShowRow(title: show.title ?? "Podcast on Nostr",
                                               subtitle: PodcastPeopleLine.text(show.people, verb: "Shared"),
                                               art: show.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                                               badge: "Nostr")
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(result.feeds) { feed in
                            PodcastDiscoveredFeedRow(feed: feed)
                        }
                    }
                }
                if !result.mentions.isEmpty {
                    MusicSectionHeader(title: "Mentioned") { EmptyView() }
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(result.mentions) { mention in
                            PodcastMentionRow(mention: mention)
                        }
                    }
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
