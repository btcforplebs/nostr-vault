import SwiftUI

/// One episode: cover, title, show, date and length, Play, the show notes,
/// and its web page when the feed gives one.
struct PodcastEpisodePage: View {
    let episode: PodcastEpisodeRef
    let onBack: () -> Void
    @ObservedObject private var player = MusicPlayerService.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @ObservedObject private var feeds = PodcastFeedLoader.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MusicBackButton(action: onBack)
            HStack(alignment: .top, spacing: 14) {
                MusicArtwork(url: episode.artworkURL, size: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(episode.title)
                        .font(.appSystem(size: 19, weight: .bold))
                        .lineLimit(4)
                        .accessibilityAddTraits(.isHeader)
                    Button { openShow() } label: {
                        Text(episode.showTitle)
                            .font(.appSystem(size: 14, weight: .semibold))
                            .foregroundColor(.accentText)
                            .lineLimit(2)
                    }
                    .buttonStyle(.plain)
                    Text(PodcastFormat.line(published: episode.published, duration: episode.duration))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            HStack(spacing: 12) {
                playButton
                if let link = episode.link.flatMap(PodcastEpisodeRef.httpURL) {
                    Button { PlatformURL.openLink(link) } label: {
                        Label("Episode page", systemImage: "safari")
                            .font(.appSystem(size: 14, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let podcaster = PodcasterZapRow.podcaster(for: episode.show, linkedNpub: linkedNpub) {
                PodcasterZapRow(podcaster: podcaster,
                                item: AudioZapItem(target: episode.podcastID.map { .podcast($0, hint: episode.link) }))
            }
            if let summary = episode.summary, !summary.isEmpty {
                Text(summary)
                    .font(.appSystem(size: 14))
                    .textSelection(.enabled)
            }
            if let id = episode.podcastID {
                Divider()
                AudioCommentsView(target: .podcast(id, hint: episode.link))
            }
        }
        .task {
            // The feed names the podcaster; the page may open before it's loaded.
            if case .feed(let url) = episode.show, feeds.feed(url) == nil { await feeds.load(url, force: false) }
        }
    }

    /// The npub the episode's feed names, once the feed is loaded.
    private var linkedNpub: String? {
        if case .feed(let url) = episode.show { return feeds.feed(url)?.linkedNpub }
        return nil
    }

    private var playButton: some View {
        let isCurrent = player.current?.id == episode.playerID
        let playing = isCurrent && player.isPlaying
        return Button { PodcastPlayback.toggle(episode) } label: {
            Label(playing ? "Pause" : (isCurrent ? "Resume" : "Play"),
                  systemImage: playing ? "pause.fill" : "play.fill")
                .font(.appSystem(size: 15, weight: .semibold))
        }
        .buttonStyle(.borderedProminent)
    }

    /// Back to the show when it opened this page, else its page.
    private func openShow() {
        if tabs.path.dropLast().last == .show(episode.show) {
            onBack()
        } else {
            tabs.open(.show(episode.show))
        }
    }
}
