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
