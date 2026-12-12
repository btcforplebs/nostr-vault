import Foundation

/// A video tile's still (NV 3.5 media engine, E6), the same rule on every
/// screen: the frame read by byte range, never the whole clip; in Low data
/// only a frame already on this device (MediaPolicy.videoPlan .stillOnly),
/// else the caller's glyph. Nothing of the clip is read until a tap.
enum MediaVideoStill {
    static func still(for url: URL, mimeType: String? = nil) async -> PlatformImage? {
        let lowData = await MainActor.run { LightMediaMode.shared.lowData }
        if lowData {
            return await Task.detached(priority: .utility) { MediaCacheService.shared.cachedThumbnail(for: url) }.value
        }
        return await MediaCacheService.shared.generateThumbnail(for: url, mimeType: mimeType, allowFullDownload: false)
    }
}
