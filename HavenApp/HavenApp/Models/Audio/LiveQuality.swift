import CoreGraphics
import Foundation

/// How much of a live stream the one player loads, for where it is shown
/// (Logen 2026-12-16: one player for the whole trip, no gap either way).
/// The stream window and the mini bar share a single AVPlayer and a single
/// item; only these caps change, which AVPlayer applies at the next segment
/// without stopping the sound. Android twin: LiveStreamScreen's ON_STOP
/// sound-only switch.
enum LiveQuality: Equatable {
    /// The window or PiP shows it: whatever the network allows.
    case full
    /// The window shows it with Low data on (media engine E1): at most 360p.
    case lowData
    /// Minimized, app in front: the lowest video variant, so reopening has
    /// frames straight away instead of waiting for video to switch on.
    case lowestVideo
    /// The app is in the background: the audio-only variant where the
    /// stream has one, else the lowest video one: AVPlayer falls back to
    /// the lowest variant when none fits under the peak bitrate.
    case soundOnly

    static func plan(shown: Bool, background: Bool, lowData: Bool) -> LiveQuality {
        if shown { return lowData ? .lowData : .full }
        return background ? .soundOnly : .lowestVideo
    }

    /// Sound only: under every video variant, over a 64 kbps audio one.
    static let soundOnlyPeakBitRate: Double = 64_000
    /// Minimized with a ladder that can't be read or has no video: a 1x1
    /// size cap alone would let AVPlayer climb to the top variant, so the
    /// sound alone (Tron #3826).
    static let unreadableLadder = LiveQuality.soundOnly
    /// The Low data ceiling on a shown stream.
    static let lowDataSize = CGSize(width: 640, height: 360)

    /// `preferredPeakBitRate` (0 = none) and `preferredMaximumResolution`
    /// (.zero = none). `lowestVideoPeak`: the stream's smallest video
    /// variant, from its master playlist, once known. A peak at it keeps
    /// AVPlayer on that variant; a resolution no variant fits does not (it
    /// climbed to the top one), and a bitrate under it reaches the
    /// audio-only variant (probe against a live ladder, 2026-12-16).
    func caps(lowestVideoPeak: Double? = nil) -> (peakBitRate: Double, maxResolution: CGSize) {
        switch self {
        case .full: return (0, .zero)
        case .lowData: return (0, Self.lowDataSize)
        case .lowestVideo:
            // Ladder not read yet: hold the variant playing now. Capping to
            // sound only first and then back up to video made two switches,
            // and one stalled 600 ms in the sim (Tron #3826 follow-up).
            guard let lowestVideoPeak, lowestVideoPeak > 0 else { return (0, CGSize(width: 1, height: 1)) }
            return (lowestVideoPeak, .zero)
        case .soundOnly: return (Self.soundOnlyPeakBitRate, CGSize(width: 1, height: 1))
        }
    }
}

/// The picture a minimized stream shows in the bar, on the lock screen and
/// behind the window until its first frame. The stream image is a banner
/// (media engine E4): none in Low data, where the host's avatar stands in.
enum LiveArt {
    static func url(streamImage: URL?, preview: URL?, avatar: URL?, lowData: Bool) -> URL? {
        if lowData { return avatar }
        return streamImage ?? preview ?? avatar
    }
}
