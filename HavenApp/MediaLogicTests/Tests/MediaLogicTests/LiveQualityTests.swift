import CoreGraphics
import XCTest
@testable import MediaLogic

/// One player for the whole trip (Logen 2026-12-16): showing, minimizing and
/// backgrounding a live stream only change its caps, never its item.
final class LiveQualityTests: XCTestCase {
    func testShownLoadsWhatTheNetworkAllows() {
        XCTAssertEqual(LiveQuality.plan(shown: true, background: false, lowData: false), .full)
        XCTAssertEqual(LiveQuality.full.caps().peakBitRate, 0)
        XCTAssertEqual(LiveQuality.full.caps().maxResolution, .zero)
    }

    /// E1: Low data keeps a ceiling on the window's video, never uncapped.
    func testShownInLowDataStaysAt360p() {
        XCTAssertEqual(LiveQuality.plan(shown: true, background: false, lowData: true), .lowData)
        XCTAssertEqual(LiveQuality.lowData.caps().maxResolution, CGSize(width: 640, height: 360))
        XCTAssertEqual(LiveQuality.lowData.caps().peakBitRate, 0)
    }

    /// Minimized in front: the lowest video variant, not audio only, so a
    /// reopened window has frames at once.
    func testMinimizedInFrontKeepsTheLowestVideo() {
        for lowData in [false, true] {
            XCTAssertEqual(LiveQuality.plan(shown: false, background: false, lowData: lowData), .lowestVideo)
        }
        // Ladder known: a peak at its smallest video variant, no size cap.
        let known = LiveQuality.lowestVideo.caps(lowestVideoPeak: 658_000)
        XCTAssertEqual(known.peakBitRate, 658_000)
        XCTAssertEqual(known.maxResolution, .zero)
        // Not read yet: hold the variant playing (no bitrate cap, which
        // would switch to audio and back).
        let pending = LiveQuality.lowestVideo.caps()
        XCTAssertEqual(pending.peakBitRate, 0)
        XCTAssertEqual(pending.maxResolution, CGSize(width: 1, height: 1))
        // Never readable, or no video in it: the sound alone, never the
        // top variant a 1x1 size cap alone climbs to (Tron #3826).
        XCTAssertEqual(LiveQuality.unreadableLadder, .soundOnly)
    }

    /// Audio only happens in the background, and only there.
    func testBackgroundDropsToSoundOnly() {
        XCTAssertEqual(LiveQuality.plan(shown: false, background: true, lowData: false), .soundOnly)
        XCTAssertEqual(LiveQuality.soundOnly.caps().peakBitRate, 64_000)
        XCTAssertEqual(LiveQuality.soundOnly.caps().maxResolution, CGSize(width: 1, height: 1))
    }

    /// PiP shows it in the background: still video.
    func testShownInBackgroundStaysVideo() {
        XCTAssertEqual(LiveQuality.plan(shown: true, background: true, lowData: false), .full)
    }

    /// E4: the stream image is a banner; Low data shows the host's avatar.
    func testArtSkipsTheBannerInLowData() {
        let image = URL(string: "https://x.test/banner.jpg")!
        let preview = URL(string: "https://x.test/preview.jpg")!
        let avatar = URL(string: "https://x.test/me.jpg")!
        XCTAssertEqual(LiveArt.url(streamImage: image, preview: preview, avatar: avatar, lowData: false), image)
        XCTAssertEqual(LiveArt.url(streamImage: nil, preview: preview, avatar: avatar, lowData: false), preview)
        XCTAssertEqual(LiveArt.url(streamImage: nil, preview: nil, avatar: avatar, lowData: false), avatar)
        XCTAssertEqual(LiveArt.url(streamImage: image, preview: preview, avatar: avatar, lowData: true), avatar)
        XCTAssertNil(LiveArt.url(streamImage: image, preview: preview, avatar: nil, lowData: true))
    }
}
