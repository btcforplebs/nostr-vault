import XCTest
@testable import MediaLogic

final class LiveVideoSwitchTests: XCTestCase {
    private func plan(shown: Bool, live: Bool = true, item: Bool = true,
                      soundOnly: Bool, playing: Bool = true) -> LiveVideoSwitch {
        LiveVideoSwitch.plan(shown: shown, isLive: live, hasItem: item,
                             itemIsSoundOnly: soundOnly, isPlaying: playing)
    }

    /// Minimize never reloads: the playing item is capped, whatever it is.
    func testMinimizeCapsTheSameItem() {
        XCTAssertEqual(plan(shown: false, soundOnly: false), .cap)
        XCTAssertEqual(plan(shown: false, soundOnly: true), .cap)
        XCTAssertEqual(plan(shown: false, soundOnly: false, playing: false), .cap)
    }

    /// Reopening a stream minimized from its window: the item has video, so
    /// only the cap comes off — no swap, no gap.
    func testReopenFullItemOnlyLiftsTheCap() {
        XCTAssertEqual(plan(shown: true, soundOnly: false), .uncap)
        XCTAssertEqual(plan(shown: true, soundOnly: false, playing: false), .uncap)
    }

    /// Reopening an item loaded as sound alone: the video copy is prepared
    /// first and swapped in once ready, never a stop and reload.
    func testReopenSoundOnlyItemSwapsWhenReady() {
        XCTAssertEqual(plan(shown: true, soundOnly: true), .swapWhenReady)
    }

    /// Paused, the next Play loads the stream fresh with its video anyway.
    func testReopenSoundOnlyPausedWaitsForPlay() {
        XCTAssertEqual(plan(shown: true, soundOnly: true, playing: false), .none)
    }

    func testNotLiveOrNothingLoadedDoesNothing() {
        XCTAssertEqual(plan(shown: true, live: false, soundOnly: false), .none)
        XCTAssertEqual(plan(shown: false, live: false, soundOnly: false), .none)
        XCTAssertEqual(plan(shown: true, item: false, soundOnly: true), .none)
        XCTAssertEqual(plan(shown: false, item: false, soundOnly: false), .none)
    }
}
