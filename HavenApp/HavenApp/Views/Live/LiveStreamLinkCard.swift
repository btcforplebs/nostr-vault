import SwiftUI

/// A linked stream that is still being looked up, or that never turned up.
/// The same size as the stream's own tile (`LiveStreamEmbedView`), so nothing
/// under it moves when the stream arrives or the lookup gives up.
struct LiveStreamLinkCard: View {
    let url: URL
    let isLoading: Bool

    var body: some View {
        if isLoading {
            tile
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading live stream")
        } else {
            Button { PlatformURL.openLink(url) } label: { tile.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Live stream not found. Link to \(LinkFallbackCard.domain(of: url))"))
                .accessibilityAddTraits(.isLink)
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isLoading {
                    Color.clear
                } else {
                    // No picture to load: the tile's own placeholder art.
                    LiveStreamThumbnail(urls: [])
                }
            }
            .frame(height: LiveStreamEmbedView.thumbnailHeight)
            .frame(maxWidth: .infinity)
            .clipped()

            CardSpace(shape: .streamCaption, font: Font.card) {
                if !isLoading {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Live stream not found")
                            .font(.appSystem(size: 14, weight: .bold))
                            .foregroundColor(.primary)
                        Label(LinkFallbackCard.domain(of: url), systemImage: "arrow.up.right")
                            .font(.appSystem(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(10)
        }
        .background(Color.platformTertiaryGroupedBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
