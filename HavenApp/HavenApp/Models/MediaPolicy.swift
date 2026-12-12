import Foundation

/// What each photo and video may load (NV 3.5 media engine). Pure rules, the
/// same rows as the web `net/media-policy.js` and the Android `MediaPolicy.kt`;
/// the shared table and test vectors are in `docs/media-engine-rules.md`.
/// Logen's answers (84f52f3e, 677c419b):
/// 1. Photos load as they always have unless Low data is on. A grid tile takes
///    the host's small copy (imeta `thumb`/`image`) when there is one. Never a
///    resize service.
/// 2. In Low data a photo takes the small copy; without one, a photo over 5 MB
///    waits for a tap and shows its size.
/// 3. A video never plays by itself. Up to 10 MB it loads ahead and plays on a
///    tap. Over 10 MB, or of unknown size, its still shows (read by byte
///    range) and nothing more is read until a tap. In Low data, the still only.
/// 4. Avatars stay as they are. Banners and link-card pictures: none in Low data.
/// Plan: RESEARCH/NV_MEDIA_ENGINE_APPLE_PLAN_2026_12_12.md.
enum MediaPolicy {
    /// In Low data a photo over this waits for a tap (Logen 84f52f3e: 5 MB, not 1 MB).
    static let lowDataPhotoCap: Int64 = 5_000_000
    /// A video up to this loads ahead (plays on a tap); a bigger one waits.
    static let videoPreloadCap: Int64 = 10_000_000

    // MARK: Low data switch

    /// Settings › Feed › Low Data: Auto follows the system's Low Data Mode
    /// (a constrained network); On and Off win over it.
    enum LowDataMode: String, CaseIterable {
        case auto, on, off

        /// A saved value; anything unknown reads as Auto.
        static func normalized(_ raw: String?) -> LowDataMode {
            raw.flatMap(LowDataMode.init(rawValue:)) ?? .auto
        }
    }

    static func lowDataOn(mode: LowDataMode, constrained: Bool) -> Bool {
        switch mode {
        case .on: return true
        case .off: return false
        case .auto: return constrained
        }
    }

    // MARK: Photos

    enum PhotoPurpose: Equatable {
        /// A feed, note or profile post photo.
        case feed
        /// A small tile: Media tab, profile grid, group grid.
        case grid
        /// A chat photo (group or DM).
        case chat
        /// Full size, after a tap. Always the original.
        case full
    }

    enum PhotoSource: Equatable {
        /// The host's small copy (imeta `thumb`, else `image`).
        case small
        /// The file itself.
        case original
        /// Nothing until a tap; the placeholder shows the size.
        case tap
    }

    /// Where a photo comes from. `bytes`: the original's size when known
    /// (imeta or HEAD); `hasSmall`: the note names a small copy.
    static func photoSource(purpose: PhotoPurpose, bytes: Int64?, hasSmall: Bool, lowData: Bool,
                            tapped: Bool = false) -> PhotoSource {
        if purpose == .full || tapped { return .original }
        if !lowData { return hasSmall && purpose == .grid ? .small : .original }
        if hasSmall { return .small }
        if let bytes, bytes > lowDataPhotoCap { return .tap }
        return .original
    }

    /// In Low data, an original of unknown size stops reading at the cap and
    /// turns into a tap (0 = no cap). After a tap it reads the whole file.
    static func photoReadCap(source: PhotoSource, lowData: Bool, tapped: Bool = false) -> Int64 {
        source == .original && lowData && !tapped ? lowDataPhotoCap : 0
    }

    // MARK: Videos

    enum VideoPlan: Equatable {
        /// Load the clip ahead (it is small); it plays on a tap.
        case preload
        /// Show its still, read by byte range; nothing more until a tap.
        case stillThenTap
        /// Low data: the poster or a frame already here, else a glyph. Nothing
        /// is read from the clip until a tap (`LightMediaRule.videoStill`).
        case stillOnly
    }

    static func videoPlan(bytes: Int64?, lowData: Bool) -> VideoPlan {
        if lowData { return .stillOnly }
        guard let bytes, bytes > 0, bytes <= videoPreloadCap else { return .stillThenTap }
        return .preload
    }

    /// Videos never play by themselves (Logen 84f52f3e). Kept as a rule so
    /// every player asks the same place.
    static let videosAutoplay = false

    // MARK: Banners and link cards

    /// A banner or a link card's picture loads, except in Low data.
    static func loadsDecor(lowData: Bool) -> Bool { !lowData }

    // MARK: Background

    /// The background refresh wait: 15 min, 60 in Low data.
    static func backgroundRefreshSeconds(lowData: Bool) -> TimeInterval { lowData ? 3600 : 900 }

    /// How often the inbox relay pulls: as configured, at least an hour in Low data.
    static func inboxPullSeconds(configured: Int, lowData: Bool) -> Int { lowData ? max(configured, 3600) : configured }

    // MARK: Labels

    /// "6.2 MB" for the tap-to-load box; nil when unknown.
    static func sizeLabel(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Low data as last seen, for code off the main actor (background
/// scheduling, the relay's launch settings). LightMediaMode keeps it.
enum LowDataNow {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value = false

    static var isOn: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    static func set(_ on: Bool) {
        lock.lock(); value = on; lock.unlock()
    }
}
