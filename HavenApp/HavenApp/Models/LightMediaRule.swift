import Foundation

/// Light media: while the Fill your feed guide runs below 5, or on a slow
/// link (Low Data Mode), feed media loads small and nothing plays by itself.
/// On weak LTE full-size photos and autoplaying video used 112 MB in 13
/// minutes and starved the follow-list lookups a new account needs to reach
/// 5 (NV_FIRST_RUN_APPLE_2026_12_03 cause 5; Logen 2026-12-03 ee12548d).
/// Android twin: LightMediaRule.kt (owed).
enum LightMediaRule {
    static func isOn(guidePhase: FillYourFeedPhase, follows: Int, lowDataMode: Bool) -> Bool {
        lowDataMode || GuideTopicOrder.applies(phase: guidePhase, follows: follows)
    }

    /// Feed video plays inline by itself only with the setting on, outside
    /// a thumbnail, and not in light media.
    static func autoplaysVideo(isThumbnail: Bool, autoplaySetting: Bool, light: Bool) -> Bool {
        !isThumbnail && autoplaySetting && !light
    }

    /// A video still never downloads the whole file in light media.
    static func avoidsFullVideoDownload(isThumbnail: Bool, light: Bool) -> Bool {
        isThumbnail || light
    }

    /// Where a feed video's still comes from.
    enum VideoStill: Equatable {
        /// A frame read from the video itself (byte ranges or the whole file).
        case frameFromVideo
        /// The note's imeta poster (`image`, else `thumb`).
        case poster
        /// A frame already cached on this device, else a video glyph.
        case cachedOrGlyph
    }

    /// In light media a video is never opened, not even by byte range: a
    /// remote frame grab read 3.6 MB of one clip on weak LTE during setup
    /// (12-03 rerun). The poster or a frame already here, else a glyph.
    /// Android: LiteMedia (poster or nothing).
    static func videoStill(light: Bool, hasPoster: Bool) -> VideoStill {
        guard light else { return .frameFromVideo }
        return hasPoster ? .poster : .cachedOrGlyph
    }

    /// The poster for each video URL in a note's imeta tags (NIP-92):
    /// `image` first, else `thumb`. Only http(s).
    static func videoPosters(tags: [[String]]) -> [String: String] {
        var out: [String: String] = [:]
        for tag in tags where tag.first == "imeta" {
            var fields: [String: String] = [:]
            for part in tag.dropFirst() {
                guard let space = part.firstIndex(of: " ") else { continue }
                let key = String(part[..<space])
                if fields[key] == nil { fields[key] = String(part[part.index(after: space)...]) }
            }
            guard let url = fields["url"], let poster = fields["image"] ?? fields["thumb"],
                  poster.hasPrefix("https://") || poster.hasPrefix("http://") else { continue }
            out[url] = poster
        }
        return out
    }

    /// GIFs animate as before, except in light media.
    static func animatesGIF(isThumbnail: Bool, animatesThumbnail: Bool, light: Bool) -> Bool {
        !light && (!isThumbnail || animatesThumbnail)
    }

    /// The size a feed photo is decoded at: thumbnail size in light media.
    static func photoMaxDimension(isThumbnail: Bool, light: Bool) -> Double {
        isThumbnail || light ? 300 : 800
    }

    /// Media downloads at once (photos, videos). Fewer in light media, so
    /// relay lookups get a share of a weak link.
    static func downloadSlots(light: Bool) -> (photos: Int, videos: Int) {
        light ? (2, 1) : (4, 2)
    }
}
