import SwiftUI

/// A boost note's episode / track (`BoostNote`) as a small Play row:
/// "▶ Play · Sense Of Awe - Haleen". Tap plays it and opens its show in
/// Audio › Podcasts; tapped again while it plays, it pauses. When the
/// episode can't be found the web page's card shows instead, as before,
/// or nothing when the row stands for no link (`BoostPlayTail`).
struct BoostPlayCard: View {
    let boost: BoostNote
    /// The link card this row replaces, if any.
    let url: URL?

    @ObservedObject private var resolver = BoostNoteResolver.shared
    @ObservedObject private var player = MusicPlayerService.shared
    /// Off, nothing is asked of the page until Play is tapped.
    @AppStorage(LinkPreviewSettings.enabledKey) private var loadPreviews = true
    @State private var tapped = false
    /// Closes the thread page or sheet the note sits in, so Audio comes
    /// forward instead of switching under it.
    @Environment(\.dismiss) private var dismiss

    private var state: BoostNoteResolver.State? { resolver.state(boost) }

    private var episode: PodcastEpisodeRef? {
        if case .found(let ref) = state { return ref }
        return nil
    }

    var body: some View {
        Group {
            if state == .notFound {
                if let url { LinkPreviewCard(url: url) }
            } else {
                row
            }
        }
        .task(id: LoadKey(boost: boost, network: loadPreviews)) {
            await resolver.prepare(boost, network: loadPreviews)
        }
    }

    private var isCurrent: Bool { episode.map(PodcastPlayback.isCurrent) ?? false }
    private var isPlaying: Bool { isCurrent && player.isPlaying }
    /// A spinner only for a tap being answered, not for the page read
    /// while scrolling.
    private var isBusy: Bool { tapped && state == .resolving }

    /// The page's picture until the feed is read.
    private var pageArtwork: URL? {
        if case .page(let link) = state { return link.artworkURL }
        return nil
    }

    private var title: String {
        boost.label ?? episode?.title ?? "Boosted episode"
    }

    /// The show, and where it plays. A feed whose GUID is only its own
    /// claim names its host instead of "Podcasts", so a look-alike shows
    /// where it really comes from.
    private var subtitle: String {
        let show = episode?.showTitle ?? boost.showTitle
        var place = "Podcasts"
        if let episode, BoostNoteResolver.claimsGUIDOnly(episode),
           case .feed(let feedURL) = episode.show, let host = URL(string: feedURL)?.host {
            place = host
        }
        return [show, place].compactMap { $0 }.joined(separator: " · ")
    }

    private var row: some View {
        Button(action: tap) {
            HStack(spacing: 10) {
                artwork
                VStack(alignment: .leading, spacing: 2) {
                    (Text(isPlaying ? "Pause" : "Play").fontWeight(.semibold).foregroundColor(.accentText)
                     + Text(" · ").foregroundColor(.secondary)
                     + Text(title).foregroundColor(isCurrent ? .accentText : .primary))
                        .font(.appSystem(size: 14, weight: .medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(Color.platformTertiaryGroupedBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.havenPurple.opacity(ConfigService.shared.config.useOLED ? 0.30 : 0.15),
                            lineWidth: ConfigService.shared.config.useOLED ? 1.2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .contextMenu {
            if let page = url ?? boost.pageURL {
                Button {
                    PlatformURL.openLink(page)
                } label: {
                    Label("Open Web Page", systemImage: "safari")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isPlaying ? "Pause" : "Play") \(title)" + (subtitle.isEmpty ? "" : ", \(subtitle)"))
        .accessibilityHint(isCurrent ? "" : "Plays it and opens the show in Audio")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("boostPlayCard")
    }

    /// The episode's art with the play glyph over it, or a plain play
    /// circle until the episode is found.
    private var artwork: some View {
        ZStack {
            if let art = episode?.artworkURL {
                MusicArtwork(url: art, size: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Color.black.opacity(0.28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if let art = pageArtwork {
                // The page picks it: the link-card image rule.
                CardThumbnailImage(url: art, maxSide: 44, decor: true, loader: { url in
                    await PeerCheckedImageFetch.data(from: url, session: MediaSessionService.shared.session)
                }) {
                    Color.accentText.opacity(0.15)
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Color.black.opacity(0.28)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentText.opacity(0.15))
            }
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.appSystem(size: 16, weight: .bold))
                    .foregroundColor(episode?.artworkURL == nil && pageArtwork == nil ? .accentText : .white)
            }
        }
        .frame(width: 44, height: 44)
    }

    private func tap() {
        if let episode {
            play(episode)
            return
        }
        tapped = true
        Task {
            if let ref = await resolver.play(boost) { play(ref) }
            tapped = false
        }
    }

    private func play(_ episode: PodcastEpisodeRef) {
        if PodcastPlayback.isCurrent(episode) {
            MusicPlayerService.shared.togglePlayPause()
            return
        }
        PodcastPlayback.toggle(episode)
        #if os(iOS)
        // A no-op on the feed itself; pops a pushed thread, closes a sheet.
        dismiss()
        #endif
        BoostAudioReveal.open(episode)
    }

    private struct LoadKey: Hashable {
        let boost: BoostNote
        let network: Bool
    }
}

/// Opens an episode's show from anywhere: Audio › Podcasts, the show's
/// page, then the episode's, so Back lands on the show. Like
/// `MusicFeedState.reveal`, it switches the Feed tab to Audio.
@MainActor
enum BoostAudioReveal {
    static func open(_ episode: PodcastEpisodeRef) {
        AudioTabState.shared.tab = .podcasts
        PodcastsTabState.shared.path = [.show(episode.show), .episode(episode)]
        if FeedService.shared.feedMode != .music { FeedService.shared.switchMode(.music) }
        NotificationCenter.default.post(name: .havenOpenFeed, object: nil)
    }
}
