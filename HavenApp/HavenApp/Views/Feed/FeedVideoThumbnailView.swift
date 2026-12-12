import SwiftUI

struct FeedVideoThumbnailView: View {
    let url: URL
    var showPlayOverlay: Bool = false
    /// When true, the preview frame is extracted from the remote asset via
    /// byte-range requests instead of downloading the entire video first. Used by
    /// condensed views so scrolling past a video never autoloads it.
    var avoidFullDownload: Bool = false
    /// Light media never opens the video for a frame (LightMediaRule.videoStill).
    var still: LightMediaRule.VideoStill = .frameFromVideo
    var poster: URL? = nil
    /// True for a square cropped tile: the frame fills it, cropped, like the
    /// photo tiles next to it. Otherwise the frame sits whole on black.
    var fills: Bool = false
    /// Reports the extracted frame's aspect ratio (width / height) once known,
    /// so the container can size the video to its natural shape.
    var onAspectRatio: ((CGFloat) -> Void)? = nil
    @State private var thumbnail: PlatformImage? = nil
    @State private var loadFailed = false

    var body: some View {
        ZStack {
            // The frame sits whole on black, like the playing clip, unless it
            // fills a cropped tile.
            if thumbnail != nil && !fills { Color.black } else { Color.platformTertiaryGroupedBackground }

            if let thumb = thumbnail {
                Image(platformImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: fills ? .fill : .fit)
                    .transition(.opacity.animation(Motion.media))
            } else if loadFailed {
                // Couldn't extract a frame without a full download — show a video
                // glyph rather than spinning forever.
                Image(systemName: "video.fill")
                    .font(.appSystem(size: 22))
                    .foregroundColor(Color.accentText.opacity(0.5))
            } else {
                ProgressView()
                    .tint(Color.havenPurple.opacity(0.6))
            }

            if showPlayOverlay && thumbnail != nil {
                Image(systemName: "play.circle.fill")
                    .font(.appSystem(size: 44))
                    .foregroundColor(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.5), radius: 4)
            }
        }
        .onAppear { loadThumbnail() }
        // Light media ended (or began): fetch the still the new way.
        .onChange(of: still) { _, _ in
            loadFailed = false
            if thumbnail == nil { loadThumbnail() }
        }
    }

    private func loadThumbnail() {
        if let cached = MediaCacheService.shared.memoryThumbnail(for: url) {
            self.thumbnail = cached
            reportAspect(cached)
            return
        }
        let still = self.still, poster = self.poster
        Task {
            let thumb: PlatformImage?
            switch still {
            case .frameFromVideo:
                thumb = await MediaCacheService.shared.generateThumbnail(for: url, allowFullDownload: !avoidFullDownload)
            case .poster:
                if let poster, let data = await MediaCacheService.shared.fetchData(url: poster) {
                    thumb = await ImageDownsampler.downsample(data: data, maxDimension: 300)
                } else {
                    thumb = nil
                }
            case .cachedOrGlyph:
                let url = self.url
                thumb = await Task.detached(priority: .utility) { MediaCacheService.shared.cachedThumbnail(for: url) }.value
            }
            await MainActor.run {
                if let thumb = thumb {
                    self.thumbnail = thumb
                    reportAspect(thumb)
                } else {
                    self.loadFailed = true
                }
            }
        }
    }

    private func reportAspect(_ image: PlatformImage) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        onAspectRatio?(size.width / size.height)
    }
}
