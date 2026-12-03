import XCTest
@testable import MediaLogic

/// NV_FIRST_RUN_APPLE_2026_12_03 cause 5: full-size media and autoplay used
/// 112 MB in 13 min on weak LTE and starved the follow lookups.
final class LightMediaRuleTests: XCTestCase {
    func testOnInTheGuideBelowFiveOrInLowDataMode() {
        XCTAssertTrue(LightMediaRule.isOn(guidePhase: .browsing, follows: 2, lowDataMode: false))
        XCTAssertTrue(LightMediaRule.isOn(guidePhase: .hint, follows: 0, lowDataMode: false))
        XCTAssertFalse(LightMediaRule.isOn(guidePhase: .browsing, follows: 5, lowDataMode: false))
        XCTAssertFalse(LightMediaRule.isOn(guidePhase: .off, follows: 0, lowDataMode: false))
        XCTAssertTrue(LightMediaRule.isOn(guidePhase: .off, follows: 300, lowDataMode: true))
    }

    func testNoAutoplayInLightMedia() {
        XCTAssertTrue(LightMediaRule.autoplaysVideo(isThumbnail: false, autoplaySetting: true, light: false))
        XCTAssertFalse(LightMediaRule.autoplaysVideo(isThumbnail: false, autoplaySetting: true, light: true))
        XCTAssertFalse(LightMediaRule.autoplaysVideo(isThumbnail: false, autoplaySetting: false, light: false))
        XCTAssertFalse(LightMediaRule.autoplaysVideo(isThumbnail: true, autoplaySetting: true, light: false))
        XCTAssertTrue(LightMediaRule.avoidsFullVideoDownload(isThumbnail: false, light: true))
        XCTAssertFalse(LightMediaRule.avoidsFullVideoDownload(isThumbnail: false, light: false))
    }

    func testStillGIFsAndSmallPhotos() {
        XCTAssertTrue(LightMediaRule.animatesGIF(isThumbnail: false, animatesThumbnail: false, light: false))
        XCTAssertFalse(LightMediaRule.animatesGIF(isThumbnail: false, animatesThumbnail: false, light: true))
        XCTAssertFalse(LightMediaRule.animatesGIF(isThumbnail: true, animatesThumbnail: true, light: true))
        XCTAssertEqual(LightMediaRule.photoMaxDimension(isThumbnail: false, light: true), 300)
        XCTAssertEqual(LightMediaRule.photoMaxDimension(isThumbnail: false, light: false), 800)
    }

    func testFewerDownloadsAtOnce() {
        XCTAssertEqual(LightMediaRule.downloadSlots(light: true).photos, 2)
        XCTAssertEqual(LightMediaRule.downloadSlots(light: true).videos, 1)
        XCTAssertEqual(LightMediaRule.downloadSlots(light: false).photos, 4)
        XCTAssertEqual(LightMediaRule.downloadSlots(light: false).videos, 2)
    }

    func testFeedMediaUsesTheRule() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Views/FeedMediaView.swift")
        let src = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(src.contains("LightMediaRule.autoplaysVideo("))
        XCTAssertTrue(src.contains("LightMediaRule.animatesGIF("))
        XCTAssertTrue(src.contains("LightMediaRule.photoMaxDimension("))
    }
}
