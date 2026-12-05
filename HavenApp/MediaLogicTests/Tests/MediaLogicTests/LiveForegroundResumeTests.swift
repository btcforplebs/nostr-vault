import XCTest
@testable import MediaLogic

/// L13: a minimized live stream must not restart over another app's sound.
final class LiveForegroundResumeTests: XCTestCase {
    func testStaysPausedWhileOtherAppPlays() {
        XCTAssertFalse(LiveForegroundResume.shouldPlay(
            pausedByInterruption: true, isLive: true, isPlaying: false, otherAudioPlaying: true))
    }

    func testResumesOnceOtherAppStopped() {
        XCTAssertTrue(LiveForegroundResume.shouldPlay(
            pausedByInterruption: true, isLive: true, isPlaying: false, otherAudioPlaying: false))
    }

    func testOwnerPausedOrSongStaysPaused() {
        XCTAssertFalse(LiveForegroundResume.shouldPlay(
            pausedByInterruption: false, isLive: true, isPlaying: false, otherAudioPlaying: false))
        XCTAssertFalse(LiveForegroundResume.shouldPlay(
            pausedByInterruption: true, isLive: false, isPlaying: false, otherAudioPlaying: false))
        XCTAssertFalse(LiveForegroundResume.shouldPlay(
            pausedByInterruption: true, isLive: true, isPlaying: true, otherAudioPlaying: false))
    }
}
