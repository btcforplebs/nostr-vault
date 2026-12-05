import XCTest
@testable import MediaLogic

/// L12: an ended or failed clip or live stream leaves the mini player.
final class MiniPlayerEndTests: XCTestCase {
    func testEndedOrFailedLiveStreamClears() {
        XCTAssertTrue(MiniPlayerEnd.shouldClear(isVideo: false, isLive: true, ended: true, failed: false))
        XCTAssertTrue(MiniPlayerEnd.shouldClear(isVideo: false, isLive: true, ended: false, failed: true))
    }

    func testEndedOrFailedClipClears() {
        XCTAssertTrue(MiniPlayerEnd.shouldClear(isVideo: true, isLive: false, ended: true, failed: false))
        XCTAssertTrue(MiniPlayerEnd.shouldClear(isVideo: true, isLive: false, ended: false, failed: true))
    }

    func testSongsAndPlayingItemsStay() {
        XCTAssertFalse(MiniPlayerEnd.shouldClear(isVideo: false, isLive: false, ended: true, failed: false))
        XCTAssertFalse(MiniPlayerEnd.shouldClear(isVideo: false, isLive: false, ended: false, failed: true))
        XCTAssertFalse(MiniPlayerEnd.shouldClear(isVideo: false, isLive: true, ended: false, failed: false))
    }
}
