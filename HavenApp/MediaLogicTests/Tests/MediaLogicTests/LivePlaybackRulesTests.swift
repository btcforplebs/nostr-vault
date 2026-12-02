import XCTest
@testable import MediaLogic

/// Livestream bug review S5/S7 (2026-12-02).
final class LivePlaybackRulesTests: XCTestCase {
    func testAnEndedStreamDoesNotLoopButAClipDoes() {
        XCTAssertFalse(LivePlaybackRules.loopsAtEnd(URL(string: "https://api.zap.stream/x/live.m3u8")!))
        XCTAssertFalse(LivePlaybackRules.loopsAtEnd(URL(string: "https://host/x/LIVE.M3U8")!))
        XCTAssertTrue(LivePlaybackRules.loopsAtEnd(URL(string: "https://host/clip.mp4")!))
        XCTAssertTrue(LivePlaybackRules.loopsAtEnd(URL(string: "https://host/abc123")!))
    }

    func testOnlyWhatTheInterruptionPausedPlaysAgain() {
        XCTAssertTrue(LivePlaybackRules.resumesAfterInterruption(pausedByIt: true, stillPlaying: false, shouldResume: true))
        XCTAssertTrue(LivePlaybackRules.resumesAfterInterruption(pausedByIt: false, stillPlaying: true, shouldResume: true),
                      "a short sound silenced it without pausing")
        XCTAssertFalse(LivePlaybackRules.resumesAfterInterruption(pausedByIt: false, stillPlaying: false, shouldResume: true),
                       "a video the user paused stays paused after a call")
        XCTAssertFalse(LivePlaybackRules.resumesAfterInterruption(pausedByIt: true, stillPlaying: false, shouldResume: false))
    }
}
