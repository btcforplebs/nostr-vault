import SwiftUI

/// A lone photo or GIF in a group bubble, at its own shape (Logen 12-06: no
/// square crop). The shape is the imeta `dim` when the message has one,
/// then the loaded image's size; a GIF plays.
struct GroupMediaPhoto: View {
    let url: URL
    let width: CGFloat
    let maxHeight: CGFloat
    /// width / height from the message's imeta `dim`.
    let hint: Double?
    let animates: Bool

    @State private var loaded: Double?
    @State private var isLoading = true
    @State private var phase: MeshMediaPhase = .loading

    var body: some View {
        let size = ChatMediaTypes.bubbleSize(aspect: loaded ?? hint, width: width, maxHeight: maxHeight)
        ZStack {
            Rectangle().fill(Color.gray.opacity(0.12))
            AnimatedImage(
                url: url,
                contentMode: .fit,
                shouldAnimate: animates,
                // A GIF's frames are decoded no bigger than the bubble draws them.
                targetSize: animates ? CGSize(width: width, height: maxHeight) : nil,
                onLoad: { s in
                    if s.width > 0, s.height > 0 { loaded = s.width / s.height }
                    isLoading = false
                    phase = .loading
                },
                onPhase: { phase = $0 }
            )
            .opacity(isLoading ? 0 : 1)
            if isLoading {
                if phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    MeshMediaStatusView(phase: phase)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel(animates ? "GIF" : "Photo")
    }
}

/// A video in a group bubble at its own shape (imeta `dim`, then the first
/// frame's), the frame whole with a play mark. Tapping opens the player.
struct GroupMediaVideo: View {
    let url: URL
    let width: CGFloat
    let maxHeight: CGFloat
    let hint: Double?

    @State private var loaded: Double?

    var body: some View {
        // 16:9 until the shape is known: most clips are, and a square would jump more.
        let size = ChatMediaTypes.bubbleSize(aspect: loaded ?? hint ?? 16.0 / 9.0, width: width, maxHeight: maxHeight)
        FeedVideoThumbnailView(url: url, showPlayOverlay: true, onAspectRatio: { loaded = Double($0) })
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .accessibilityLabel("Video")
    }
}

/// A square cell of the several-photos grid: cropped, a GIF still plays.
struct GroupMediaGridCell: View {
    let url: URL
    let side: CGFloat
    let animates: Bool

    var body: some View {
        Group {
            if animates {
                AnimatedImage(url: url, contentMode: .fill, shouldAnimate: true,
                              targetSize: CGSize(width: side, height: side))
            } else {
                RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600))
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }
}

enum GroupMediaKind {
    /// A GIF or animated WebP: by its extension, or the type imeta / the probe named.
    static func animates(_ url: URL, mime: String?) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "gif" || ext == "webp" { return true }
        guard let mime = mime?.lowercased() else { return false }
        return mime == "image/gif" || mime == "image/webp"
    }
}
