import SwiftUI

/// A rich link preview card that fetches and displays OpenGraph metadata.
/// Matches the visual style of QuotedNoteView for consistency.
struct LinkPreviewCard: View {
    let url: URL

    @State private var metadata: LinkPreviewMetadata?
    @State private var isLoading = true
    /// Settings › Privacy › Load Link Previews. Off, the card asks nothing of
    /// the linked site and shows only the domain.
    @AppStorage(LinkPreviewSettings.enabledKey) private var loadPreviews = true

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
                LinkFallbackCard(url: url)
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
            HStack(alignment: .top, spacing: 10) {
                // OG image thumbnail
                if let imageURL = meta.imageURL {
                    ogImageView(imageURL)
                }

                // Text content
                VStack(alignment: .leading, spacing: 3) {
                    // Site name
                    if let siteName = meta.siteName, !siteName.isEmpty {
                        Text(siteName)
                            .font(.appSystem(size: 10, weight: .medium))
                            .foregroundColor(.secondary.opacity(0.7))
                            .lineLimit(1)
                    }

                    // Title
                    if let title = meta.title {
                        Text(CleanMode.shown(title))
                            .font(.appSystem(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    // Description
                    if let desc = meta.description, !desc.isEmpty {
                        Text(CleanMode.shown(desc))
                            .font(.appSystem(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    // Domain
                    Text(displayDomain)
                        .font(.appSystem(size: 10, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.6))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        CachedAsyncImage(url: imageURL, decor: true) { image in
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.platformTertiaryGroupedBackground
        } loader: { url in
            // Same checked-address rule as the page: no image from a private peer.
            await PeerCheckedImageFetch.data(from: url, session: MediaSessionService.shared.session)
        }
        .frame(width: 72, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Placeholder

    private var shimmerPlaceholder: some View {
        HStack(spacing: 10) {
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
        }
        .padding(10)
        .background(Color.platformTertiaryGroupedBackground.opacity(0.5))
        .cornerRadius(8)
    }

    // MARK: - Helpers

    private var displayDomain: String {
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private struct LoadKey: Equatable {
        let url: URL
        let enabled: Bool
    }

    private func loadMetadata() async {
        metadata = nil
        isLoading = true
        let result = await LinkPreviewService.shared.fetchMetadata(for: url)
        guard !Task.isCancelled else { return }
        withAnimation(Motion.media) {
            metadata = result
            isLoading = false
        }
    }
}

/// A link with nothing richer to show: the domain alone, in the same chrome as
/// a full preview. Note text no longer carries URLs, so any card that can fail
/// to load falls back to this rather than letting the link vanish.
struct LinkFallbackCard: View {
    let url: URL

    var body: some View {
        Button {
            PlatformURL.openLink(url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.appSystem(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(displayDomain)
                    .font(.appSystem(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.appSystem(size: 10, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.6))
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
        .accessibilityLabel(Text("Link to \(displayDomain)"))
    }

    private var displayDomain: String {
        guard let host = url.host else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
