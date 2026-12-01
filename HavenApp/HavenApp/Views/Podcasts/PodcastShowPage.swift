import SwiftUI

/// A show's page: cover, title, Subscribe, notes, then its episodes newest
/// first. An RSS show is read from its own feed; a Nostr show from its
/// key's events.
struct PodcastShowPage: View {
    let show: PodcastShowRef
    let onBack: () -> Void
    @ObservedObject private var feeds = PodcastFeedLoader.shared
    @ObservedObject private var nostrShows = PodcastNostrShowLoader.shared
    @ObservedObject private var store = PodcastSubscriptionStore.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @State private var notesExpanded = false

    /// What the page shows, from either kind of show.
    private struct Content {
        var title: String
        var author: String?
        var summary: String?
        var art: URL?
        var license: String?
        var linkedNpub: String?
        var isBlocked = false
        var episodes: [PodcastEpisodeRef]
        /// The show's NIP-73 ID, which show comments and likes name.
        var podcastID: PodcastID?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MusicBackButton(action: onBack)
            if let content {
                header(content)
                if content.isBlocked {
                    Label("The publisher asked apps not to list this show.", systemImage: "hand.raised")
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary)
                }
                episodes(content.episodes)
                if let id = content.podcastID {
                    Divider()
                    AudioCommentsView(target: .podcast(id, hint: nil))
                }
            } else if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 14))
                    .foregroundColor(.secondary)
                Button("Try again") { Task { await load(force: true) } }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
            }
        }
        .task { await load(force: false) }
    }

    private var content: Content? {
        switch show {
        case .feed(let url):
            guard let feed = feeds.feed(url) else { return nil }
            return Content(title: feed.title.isEmpty ? PodcastFormat.host(url) : feed.title,
                           author: feed.author, summary: feed.summary.map(PodcastText.plain),
                           art: feed.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                           license: feed.license, linkedNpub: feed.linkedNpub, isBlocked: feed.isBlocked,
                           episodes: feed.playableEpisodes.compactMap { PodcastEpisodeRef(episode: $0, feed: feed, feedURL: url) },
                           podcastID: feed.id ?? .show(PodcastID.feedGUID(forFeedURL: url)))
        case .nostr(let pubkey):
            guard let s = nostrShows.show(pubkey) else { return nil }
            return Content(title: s.title ?? "Podcast on Nostr", author: nil,
                           summary: s.summary.map(PodcastText.plain),
                           art: s.imageURL.flatMap(PodcastEpisodeRef.httpURL),
                           episodes: s.episodes.compactMap { PodcastEpisodeRef(nostr: $0, show: s) })
        }
    }

    private var failure: String? {
        switch show {
        case .feed(let url):
            if case .failed(let message) = feeds.state(url) { return message }
            return nil
        case .nostr:
            // A fetched Nostr show always has a page, maybe with no episodes.
            return nil
        }
    }

    private func load(force: Bool) async {
        switch show {
        case .feed(let url): await feeds.load(url, force: force)
        case .nostr(let pubkey):
            if force || nostrShows.show(pubkey) == nil { await nostrShows.load(pubkey, force: force) }
        }
    }

    private func header(_ c: Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                MusicArtwork(url: c.art, size: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(c.title)
                        .font(.appSystem(size: 20, weight: .bold))
                        .lineLimit(3)
                        .accessibilityAddTraits(.isHeader)
                    if let author = c.author {
                        Text(author).font(.appSystem(size: 14)).foregroundColor(.secondary).lineLimit(2)
                    }
                    subscribeButton
                }
            }
            if let summary = c.summary, !summary.isEmpty {
                Text(summary)
                    .font(.appSystem(size: 14))
                    .lineLimit(notesExpanded ? nil : 4)
                    .onTapGesture { notesExpanded.toggle() }
            }
            if let podcaster = PodcasterZapRow.podcaster(for: show, linkedNpub: c.linkedNpub) {
                PodcasterZapRow(podcaster: podcaster,
                                item: AudioZapItem(target: c.podcastID.map { .podcast($0, hint: nil) }))
            }
            if let license = c.license {
                Text("License: \(license)").font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
    }

    private var subscribeButton: some View {
        let item = show.subscription
        let subscribed = store.contains(item)
        return Button {
            subscribed ? store.unsubscribe(item) : store.subscribe(item)
        } label: {
            Label(subscribed ? "Subscribed" : "Subscribe", systemImage: subscribed ? "checkmark" : "plus")
                .font(.appSystem(size: 14, weight: .semibold))
        }
        .buttonStyle(.borderedProminent)
        .disabled(!store.canEdit || store.isSaving)
    }

    @ViewBuilder
    private func episodes(_ list: [PodcastEpisodeRef]) -> some View {
        MusicSectionHeader(title: "Episodes") { EmptyView() }
        if list.isEmpty {
            Text("No episodes to play yet.")
                .font(.appSystem(size: 14))
                .foregroundColor(.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list) { episode in
                    PodcastEpisodeRow(episode: episode) { tabs.open(.episode(episode)) }
                    Divider()
                }
            }
        }
    }
}
