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
    /// Each try is a new `AnimatedImage`, which loads once when it is made.
    @State private var attempt = 0
    @State private var failures = 0

    var body: some View {
        let size = ChatMediaTypes.bubbleSize(aspect: loaded ?? hint, width: width, maxHeight: maxHeight)
        let failed = isLoading && phase.isFailure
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
                onPhase: { next in
                    if next.isFailure { loadFailed(next) } else { phase = next }
                }
            )
            .id(attempt)
            .opacity(isLoading ? 0 : 1)
            if isLoading {
                if phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    MeshMediaStatusView(phase: phase)
                    if failed { MediaRetryHint() }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        // A failed photo's tap tries it again, ahead of the bubble's own tap (which opens the viewer).
        .highPriorityGesture(TapGesture().onEnded { tryAgain() }, including: failed ? .all : .subviews)
        .accessibilityLabel(failed ? "Photo didn't load. Tap to try again." : animates ? "GIF" : "Photo")
    }

    /// The first failure tries again by itself after a pause, the spinner
    /// still up; the next one says so and waits for a tap (MediaLoadRetry).
    private func loadFailed(_ next: MeshMediaPhase) {
        failures += 1
        guard MediaLoadRetry.retriesItself(afterFailures: failures) else {
            phase = next
            return
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(MediaLoadRetry.autoRetryDelay * 1_000_000_000))
            tryAgain()
        }
    }

    private func tryAgain() {
        phase = .loading
        attempt += 1
    }
}

/// "Try again" under a failed photo's or video's status line.
struct MediaRetryHint: View {
    var body: some View {
        VStack {
            Spacer()
            Label("Try again", systemImage: "arrow.clockwise")
                .font(.appSystem(size: 12, weight: .semibold))
                .foregroundColor(.accentText)
                .padding(.bottom, 10)
        }
        .accessibilityHidden(true)
    }
}

/// A video in a group bubble at its own shape (imeta `dim`, then the first
/// frame's), the frame whole with a play mark. Tapping opens the player.
///
/// The frame is read from the server by byte range, never by downloading the
/// video: a 40 MB clip showed nothing until all 40 MB were in (group media
/// loading, 2026-12-11); about 1 MB is read instead. A frame that can't be
/// read tries once more by itself (MediaLoadRetry), and again when the bubble
/// comes back on screen; the tap still opens the player, which streams the
/// clip either way.
struct GroupMediaVideo: View {
    let url: URL
    let width: CGFloat
    let maxHeight: CGFloat
    let hint: Double?

    @State private var loaded: Double?
    @State private var frame: PlatformImage?
    @State private var isLoading = false
    @State private var failures = 0

    var body: some View {
        // 16:9 until the shape is known: most clips are, and a square would jump more.
        let size = ChatMediaTypes.bubbleSize(aspect: loaded ?? hint ?? 16.0 / 9.0, width: width, maxHeight: maxHeight)
        ZStack {
            if frame != nil { Color.black } else { Color.platformTertiaryGroupedBackground }
            if let frame {
                Image(platformImage: frame)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .transition(.opacity.animation(Motion.media))
            } else if isLoading {
                ProgressView().tint(Color.havenPurple.opacity(0.6))
            }
            // No frame is not no video: the play mark stays, the player may still get it.
            if frame != nil || !isLoading {
                Image(systemName: "play.circle.fill")
                    .font(.appSystem(size: 44))
                    .foregroundColor(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.5), radius: 4)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .accessibilityLabel("Video")
        .onAppear {
            guard frame == nil, !isLoading else { return }
            failures = 0
            loadFrame()
        }
    }

    private func loadFrame() {
        if let cached = MediaCacheService.shared.memoryThumbnail(for: url) {
            show(cached)
            return
        }
        isLoading = true
        Task {
            if let image = await MediaCacheService.shared.generateThumbnail(for: url, allowFullDownload: false) {
                show(image)
                return
            }
            failures += 1
            guard MediaLoadRetry.retriesItself(afterFailures: failures) else {
                isLoading = false
                return
            }
            try? await Task.sleep(nanoseconds: UInt64(MediaLoadRetry.autoRetryDelay * 1_000_000_000))
            loadFrame()
        }
    }

    private func show(_ image: PlatformImage) {
        frame = image
        isLoading = false
        if image.size.width > 0, image.size.height > 0 { loaded = Double(image.size.width / image.size.height) }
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
                RetryableAsyncImage(url: url, contentMode: .fill, targetSize: CGSize(width: 600, height: 600),
                                    retriesOnFailure: true)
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
