import SwiftUI

/// A rich link preview card that fetches and displays OpenGraph metadata.
/// Matches the visual style of QuotedNoteView for consistency.
struct LinkPreviewCard: View {
    let url: URL

    /// The link's preview, or that it has none; nil while it loads. Kept with
    /// its URL, so a card handed another link never shows the old one's.
    @State private var loaded: (url: URL, preview: SavedLinkPreview)?
    /// Settings › Privacy › Load Link Previews. Off, the card asks nothing of
    /// the linked site and shows only the domain.
    @AppStorage(LinkPreviewSettings.enabledKey) private var loadPreviews = true

    init(url: URL) {
        self.url = url
        // A preview fetched before is drawn on the first frame, not after a
        // placeholder each time the card scrolls back.
        _loaded = State(initialValue: LinkPreviewService.shared.savedPreview(for: url).map { (url, $0) })
    }

    private var metadata: LinkPreviewMetadata? { loaded?.url == url ? loaded?.preview.metadata : nil }
    private var isLoading: Bool { loaded?.url != url }

    var body: some View {
        // A Wavlake song plays right here instead of opening a web page.
        if let trackId = WavlakeLink.trackId(from: url) {
            WavlakeTrackCard(trackId: trackId, fallbackURL: url)
        } else if let coordinate = QuoteReference.liveStreamCoordinate(in: url) {
            // A stream link plays in place, like a quoted stream does.
            LiveStreamReferenceView(coordinate: coordinate, fallbackURL: url)
        } else {
            preview
        }
    }

    private var preview: some View {
        Group {
            // Loading, loaded and failed are one height (`CardSpace`). With
            // previews off the card never loads, so it stays one line.
            if !loadPreviews {
                LinkFallbackCard(url: url)
            } else if let videoId = YouTubeLink.videoId(from: url) {
                // The thumbnail needs no lookup, so it shows while the title
                // loads, and stays (titled "YouTube") if the lookup fails, as
                // on Android.
                YouTubeLinkCard(url: url, videoId: videoId, metadata: metadata, isLoading: isLoading)
            } else if let metadata = metadata, metadata.title != nil {
                cardContent(metadata)
            } else if isLoading {
                shimmerPlaceholder
            } else {
                // Note text no longer carries the URL, so a site with no
                // preview still needs a card or the link would vanish.
                LinkFallbackCard(url: url, holds: .link)
            }
        }
        // Keyed on the URL, not on appearance: SwiftUI reuses a view's state
        // when it reuses its identity, and a card that only ever loaded once
        // would keep showing the first link's preview if its row were ever
        // handed a second URL.
        .task(id: LoadKey(url: url, enabled: loadPreviews)) {
            guard loadPreviews else { return }
            await loadMetadata()
        }
    }

    // MARK: - Card Content

    @ViewBuilder
    private func cardContent(_ meta: LinkPreviewMetadata) -> some View {
        Button {
            PlatformURL.openLink(url)
        } label: {
            CardSpace(shape: .link, font: Font.card) { HStack(alignment: .top, spacing: 10) {
                // OG image thumbnail
                if let imageURL = meta.imageURL {
                    ogImageView(imageURL)
                }

                // Text content
                VStack(alignment: .leading, spacing: 3) {
                    // Domain first: a long site name can't push it out.
                    Text(sourceLine(meta))
                        .font(.appSystem(size: 10, weight: .medium))
                        .foregroundColor(.secondary.opacity(0.7))
                        .lineLimit(1)

                    // Title
                    if let title = meta.title {
                        Text(CleanMode.shown(title))
                            .font(.appSystem(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Description: two lines under a short title, one under
                    // a long one.
                    if let desc = meta.description, !desc.isEmpty {
                        Text(CleanMode.shown(desc))
                            .font(.appSystem(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .layoutPriority(-1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } }
            .padding(10)
            .background(Color.platformTertiaryGroupedBackground)
            .cornerRadius(8)
            .overlay(cardBorder)
        }
        .buttonStyle(.plain)
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 8)
            // Embedded in a note, so it tracks QuotedNoteView — its
            // direct peer — rather than sitting fainter than the card
            // it lives inside.
            .stroke(
                Color.havenPurple.opacity(ConfigService.shared.config.useOLED ? 0.30 : 0.15),
                lineWidth: ConfigService.shared.config.useOLED ? 1.2 : 1
            )
    }

    // MARK: - OG Image

    private func ogImageView(_ imageURL: URL) -> some View {
        CardThumbnailImage(url: imageURL, maxSide: 72, decor: true, loader: { url in
            // Same checked-address rule as the page: no image from a private peer.
            await PeerCheckedImageFetch.data(from: url, session: MediaSessionService.shared.session)
        }) {
            Color.platformTertiaryGroupedBackground
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Placeholder

    private var shimmerPlaceholder: some View {
        CardSpace(shape: .link, font: Font.card, alignment: .leading) { HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.platformTertiaryGroupedBackground)
                .frame(width: 72, height: 72)

            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.platformTertiaryGroupedBackground)
                    .frame(height: 12)
                    .frame(maxWidth: 180)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.platformTertiaryGroupedBackground)
                    .frame(height: 10)
                    .frame(maxWidth: 140)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } }
        .padding(10)
        .background(Color.platformTertiaryGroupedBackground.opacity(0.5))
        .cornerRadius(8)
    }

    // MARK: - Helpers

    /// "example.com · Example News", or the domain alone.
    private func sourceLine(_ meta: LinkPreviewMetadata) -> String {
        let domain = LinkFallbackCard.domain(of: url)
        guard let site = meta.siteName, !site.isEmpty, site.lowercased() != domain.lowercased() else { return domain }
        return "\(domain) · \(site)"
    }

    private struct LoadKey: Equatable {
        let url: URL
        let enabled: Bool
    }

    private func loadMetadata() async {
        if let saved = LinkPreviewService.shared.savedPreview(for: url) {
            loaded = (url, saved)
            return
        }
        let result = await LinkPreviewService.shared.fetchMetadata(for: url)
        guard !Task.isCancelled else { return }
        withAnimation(Motion.media) {
            loaded = (url, result.map(SavedLinkPreview.found) ?? .failed)
        }
    }
}

extension Font {
    /// The app font as `CardSpace` takes it.
    @MainActor
    static func card(_ size: CGFloat, _ weight: Font.Weight) -> Font { .appSystem(size: size, weight: weight) }
}

/// A link with nothing richer to show: the domain alone, in the same chrome as
/// a full preview. Note text no longer carries URLs, so any card that can fail
/// to load falls back to this rather than letting the link vanish.
struct LinkFallbackCard: View {
    let url: URL
    /// The card this one stands in for after it failed to load: the link keeps
    /// that card's height, so nothing below moves up. Nil draws one line.
    var holds: CardShape?

    var body: some View {
        Button {
            PlatformURL.openLink(url)
        } label: {
            Group {
                if let holds {
                    CardSpace(shape: holds, font: Font.card, alignment: .leading) { row }
                } else {
                    row
                }
            }
            .padding(10)
            .background(Color.platformTertiaryGroupedBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        Color.havenPurple.opacity(ConfigService.shared.config.useOLED ? 0.30 : 0.15),
                        lineWidth: ConfigService.shared.config.useOLED ? 1.2 : 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Link to \(Self.domain(of: url))"))
    }

    private var row: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.appSystem(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            Text(Self.domain(of: url))
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.right")
                .font(.appSystem(size: 10, weight: .semibold))
                .foregroundColor(.secondary.opacity(0.6))
        }
    }

    static func domain(of url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
