import SwiftUI

/// What a media tile shows: the photo, the video's frame, a GIF, or a stand-in
/// for audio and unknown files. The Media tab's `MediaGridItem` and the
/// compose media picker both draw it, so their tiles look the same.
struct MediaTileFace: View {
    let item: MediaItem

    var body: some View {
        Group {
            // Use item.type instead of url extension checks for Blossom compatibility
            if item.type == .video {
                VideoThumbnailView(url: item.url, mimeType: item.mimeType, showsSpinner: false)
            } else if item.type == .audio {
                ZStack {
                    Color(red: 0.1, green: 0.1, blue: 0.14)
                    Image(systemName: "waveform")
                        .font(.appSystem(size: 36))
                        .foregroundColor(.accentText)
                }
            } else if item.type == .unknown {
                ZStack {
                    Color(red: 0.1, green: 0.1, blue: 0.14)
                    VStack(spacing: 4) {
                        Image(systemName: "doc.fill")
                            .font(.appSystem(size: 28))
                            .foregroundColor(.accentText.opacity(0.6))
                        if let mime = item.mimeType {
                            Text(mime)
                                .font(.appSystem(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(4)
                }
            } else if item.isAnimatedGIF {
                AnimatedThumbnail(url: item.url)
                    .meshMediaNote(for: item)
            } else {
                // Default to image for non-video/audio items
                RetryableAsyncImage(url: item.url, contentMode: .fill, targetSize: CGSize(width: 250, height: 250),
                                    showsSpinner: false)
                    .meshMediaNote(for: item)
            }
        }
    }
}
