import XCTest
@testable import MediaLogic

/// Audio plan B9 PR 2: what minimize does with a page (Logen 2026-12-01: a
/// page that plays nothing closes, no silent pill).
final class WebAudioRulesTests: XCTestCase {
    private func state(found: Bool, playing: Bool = false, hasPlayed: Bool = false) -> WebMediaDriver.State {
        WebMediaDriver.State(found: found, playing: playing, hasPlayed: hasPlayed, currentTime: 0, duration: 60,
                             live: false, kind: "audio", title: "t", artist: "", album: "", artwork: nil,
                             mediaCount: found ? 1 : 0, crossOriginFrames: 0)
    }

    func testPlayingOrPausedPageStays() {
        XCTAssertTrue(WebAudioRules.keepsOnMinimize(state(found: true, playing: true, hasPlayed: true)))
        XCTAssertTrue(WebAudioRules.keepsOnMinimize(state(found: true, hasPlayed: true)), "paused after playing")
    }

    func testSilentPageCloses() {
        XCTAssertFalse(WebAudioRules.keepsOnMinimize(state(found: false)))
        XCTAssertFalse(WebAudioRules.keepsOnMinimize(state(found: true)), "a player nobody started")
        XCTAssertFalse(WebAudioRules.keepsOnMinimize(nil), "a page that can't be read")
    }

    func testEmbedWebKitSaysPlaysStays() {
        XCTAssertTrue(WebAudioRules.keepsOnMinimize(state(found: false), pagePlays: true))
        XCTAssertTrue(WebAudioRules.keepsOnMinimize(nil, pagePlays: true))
    }
}
