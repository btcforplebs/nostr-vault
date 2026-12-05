import XCTest
@testable import MediaLogic

/// 12-03 rerun: a 3.6 MB video download stayed open during the guide. The
/// light-media still used to come from a remote frame grab of the video
/// itself (byte ranges). In light media the video is never opened now.
final class LightMediaVideoStillTests: XCTestCase {
    func testLightNeverReadsTheVideo() {
        XCTAssertNotEqual(LightMediaRule.videoStill(light: true, hasPoster: false), .frameFromVideo)
        XCTAssertNotEqual(LightMediaRule.videoStill(light: true, hasPoster: true), .frameFromVideo)
    }

    func testLightUsesThePosterThenACachedFrame() {
        XCTAssertEqual(LightMediaRule.videoStill(light: true, hasPoster: true), .poster)
        XCTAssertEqual(LightMediaRule.videoStill(light: true, hasPoster: false), .cachedOrGlyph)
    }

    func testOutsideLightTheFrameComesFromTheVideoAsBefore() {
        XCTAssertEqual(LightMediaRule.videoStill(light: false, hasPoster: true), .frameFromVideo)
    }

    func testPostersFromImetaImageThenThumb() {
        let tags = [
            ["imeta", "url https://v.example/a.mp4", "m video/mp4", "image https://v.example/a.jpg", "thumb https://v.example/a_t.jpg"],
            ["imeta", "url https://v.example/b.mp4", "thumb https://v.example/b_t.jpg"],
            ["imeta", "url https://v.example/c.mp4", "image blossom:abc"],
            ["imeta", "url https://v.example/d.mp4"],
            ["t", "art"],
        ]
        XCTAssertEqual(LightMediaRule.videoPosters(tags: tags), [
            "https://v.example/a.mp4": "https://v.example/a.jpg",
            "https://v.example/b.mp4": "https://v.example/b_t.jpg",
        ])
    }
}
