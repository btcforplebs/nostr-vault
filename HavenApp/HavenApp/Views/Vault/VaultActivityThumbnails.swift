import SwiftUI

/// The media in a Vault-list line, as a tight row of small squares under its
/// words. Three at most; the last one counts the rest. A picture opens the
/// media viewer, with the line's other pictures there to swipe; a video or
/// YouTube link shows its still with a play mark and takes no tap of its own,
/// so the tap opens the post, as the rest of the line does (Logen 2026-12-15).
/// GIFs play.
struct VaultActivityThumbnails: View {
    let urls: [URL]
    /// The note's tags, to tell an imeta-only video from a picture.
    var tags: [[String]] = []
    var onTap: ((URL, [URL]) -> Void)? = nil

    static let side: CGFloat = 56
    private static let shown = 3

    var body: some View {
        let visible = Array(urls.prefix(Self.shown))
        let hidden = urls.count - visible.count
        let pictures = urls.filter { !playable($0) }
        HStack(spacing: 6) {
            ForEach(Array(visible.enumerated()), id: \.offset) { index, url in
                thumbnail(url, pictures: pictures)
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        if hidden > 0, index == visible.count - 1 {
                            ZStack {
                                Color.black.opacity(0.45)
                                Text("+\(hidden)")
                                    .font(.appSystem(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .allowsHitTesting(false)
                        } else if playable(url) {
                            playMark
                        }
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label(pictures: pictures.count, videos: urls.count - pictures.count))
        // The row folds this into its own element; the action keeps the
        // pictures openable with VoiceOver (V-A14). Videos open with the row.
        .accessibilityActions {
            if let first = pictures.first {
                Button(pictures.count == 1 ? "Open picture" : "Open pictures") { onTap?(first, pictures) }
            }
        }
    }

    @ViewBuilder
    private func thumbnail(_ url: URL, pictures: [URL]) -> some View {
        if let videoId = YouTubeLink.videoId(from: url) {
            CachedAsyncImage(url: YouTubeLink.thumbnailURL(videoId: videoId), decor: true) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.platformSecondaryGroupedBackground
            }
            .allowsHitTesting(false)
        } else if playable(url) {
            // No tap: it falls through to the row, which opens the post.
            FeedMediaView(url: url, isThumbnail: true)
                .allowsHitTesting(false)
        } else {
            FeedMediaView(url: url, onTap: onTap.map { tap in { tap(url, pictures) } },
                          isThumbnail: true, animatesThumbnail: true)
        }
    }

    private func playable(_ url: URL) -> Bool {
        VaultActivity.isPlayable(url, tags: tags)
    }

    private var playMark: some View {
        Image(systemName: "play.fill")
            .font(.appSystem(size: 11, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color.black.opacity(0.55)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func label(pictures: Int, videos: Int) -> String {
        [pictures == 0 ? nil : pictures == 1 ? "1 picture" : "\(pictures) pictures",
         videos == 0 ? nil : videos == 1 ? "1 video" : "\(videos) videos"]
            .compactMap { $0 }.joined(separator: ", ")
    }
}
