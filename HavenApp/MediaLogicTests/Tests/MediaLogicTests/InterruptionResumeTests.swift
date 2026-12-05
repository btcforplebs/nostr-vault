import XCTest
@testable import MediaLogic

/// L7: a song or stream an interruption stopped plays again at its end,
/// whichever comes first, the player's watcher or the interruption.
final class InterruptionResumeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testBeganBeforeTheWatcherResumes() {
        var r = InterruptionResume()
        r.setPlaying(true)
        XCTAssertTrue(r.began(at: t0))
        r.setPlaying(false)
        r.watcherSawPause(at: t0.addingTimeInterval(0.05))
        XCTAssertTrue(r.ended(shouldResume: true))
    }

    func testWatcherBeforeBeganStillResumes() {
        var r = InterruptionResume()
        r.setPlaying(true)
        r.setPlaying(false)
        r.watcherSawPause(at: t0)
        XCTAssertTrue(r.began(at: t0.addingTimeInterval(0.1)))
        XCTAssertTrue(r.ended(shouldResume: true))
    }

    func testAnEarlierPauseIsNotTheInterruptions() {
        var r = InterruptionResume()
        r.setPlaying(true)
        r.setPlaying(false)
        r.watcherSawPause(at: t0)   // headphones unplugged
        XCTAssertFalse(r.began(at: t0.addingTimeInterval(30)))
        XCTAssertFalse(r.ended(shouldResume: true))
    }

    func testOwnerPauseNeverResumes() {
        var r = InterruptionResume()
        r.setPlaying(true)
        r.ownerStopped()
        XCTAssertFalse(r.began(at: t0))
        XCTAssertFalse(r.ended(shouldResume: true))
    }

    func testNoResumeWithoutShouldResume() {
        var r = InterruptionResume()
        r.setPlaying(true)
        _ = r.began(at: t0)
        XCTAssertFalse(r.ended(shouldResume: false))
    }
}
