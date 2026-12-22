import SwiftUI

/// A YouTube link: a full-width 16:9 thumbnail with a play mark, then the
/// title and channel. The thumbnail is built from the video ID, so it draws
/// at once; the title arrives from oEmbed (`metadata` nil until then). Tapping
/// opens the video outside the note, as every link card does — no embedded
/// player, which would load YouTube's tracking for everyone scrolling past.
/// Android: YouTubeLinkCard.kt; web: LinkCard.jsx.
struct YouTubeLinkCard: View {
    let url: URL
    let videoId: String
    let metadata: LinkPreviewMetadata?
    var isLoading = false

    /// Wide enough for a phone in portrait, and no wider on iPad or Mac,
    /// where a full-column 16:9 frame would push the note off screen.
    private static let maxWidth: CGFloat = 560

    var body: some View {
        Button {
            PlatformURL.openLink(url)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                thumbnail
                // Room for a two-line title from the start: the title arrives
                // later, and a second line pushed the posts below down.
                CardSpace(shape: .videoCaption, font: Font.card) { caption }
                    .padding(10)
            }
            .background(Color.platformTertiaryGroupedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(
                        Color.havenPurple.opacity(ConfigService.shared.config.useOLED ? 0.30 : 0.15),
                        lineWidth: ConfigService.shared.config.useOLED ? 1.2 : 1
                    )
            )
            .frame(maxWidth: Self.maxWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
        .accessibilityAddTraits(.isLink)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let title = metadata?.title ?? (isLoading ? nil : "YouTube") {
                Text(CleanMode.shown(title))
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.platformSecondaryGroupedBackground)
                    .frame(maxWidth: 220)
                    .frame(height: 13)
            }
            Text(byline)
                .font(.appSystem(size: 12, weight: .regular))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    private var thumbnail: some View {
        Color.platformSecondaryGroupedBackground
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(
                // A full-width 16:9 card: never wider than the screen draws.
                CardThumbnailImage(url: metadata?.imageURL ?? YouTubeLink.thumbnailURL(videoId: videoId), maxSide: 700, decor: true) {
                    Color.platformSecondaryGroupedBackground
                }
            )
            .clipped()
            .overlay(playMark)
            .overlay(alignment: .topLeading) {
                if YouTubeLink.isShort(url) {
                    Text("Shorts")
                        .font(.appSystem(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .padding(8)
                }
            }
    }

    private var playMark: some View {
        Image(systemName: "play.fill")
            .font(.appSystem(size: 18, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 44, height: 44)
            .background(Circle().fill(Color.black.opacity(0.55)))
            .accessibilityHidden(true)
    }

    private var byline: String {
        [metadata?.author, "youtube.com"].compactMap { $0 }.joined(separator: " · ")
    }

    private var accessibilityText: String {
        var text = "YouTube video"
        if let title = metadata?.title { text += ": \(title)" }
        if let author = metadata?.author { text += ", by \(author)" }
        return text
    }
}
