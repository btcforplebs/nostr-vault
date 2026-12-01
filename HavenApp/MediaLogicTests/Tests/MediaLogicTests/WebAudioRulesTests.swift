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

/// Audio plan B9 PR 3: what the pill and the lock screen show for a page.
final class WebPillInfoTests: XCTestCase {
    private func state(title: String = "", artist: String = "", artwork: String? = nil,
                       duration: Double? = 1800, live: Bool = false) -> WebMediaDriver.State {
        WebMediaDriver.State(found: true, playing: true, hasPlayed: true, currentTime: 10, duration: duration,
                             live: live, kind: "audio", title: title, artist: artist, album: "", artwork: artwork,
                             mediaCount: 1, crossOriginFrames: 0)
    }

    func testMediaSessionWins() {
        let info = WebAudioRules.info(state(title: "Episode 12", artist: "The Show", artwork: "https://a/l.jpg"),
                                      pageTitle: "Fountain", host: "fountain.fm")
        XCTAssertEqual(info, WebPillInfo(title: "Episode 12", artist: "The Show",
                                         artworkURL: URL(string: "https://a/l.jpg"), duration: 1800, isLive: false))
    }

    func testFallsBackToPageTitleAndHost() {
        let info = WebAudioRules.info(state(), pageTitle: "  My page ", host: "example.com")
        XCTAssertEqual(info.title, "My page")
        XCTAssertEqual(info.artist, "example.com")
        XCTAssertEqual(WebAudioRules.info(nil, pageTitle: "", host: "").title, "Web page")
        XCTAssertEqual(WebAudioRules.info(state(), pageTitle: "", host: "radio.example").artist, "",
                       "the host is the title then, not shown twice")
    }

    func testOnlyWebArtworkAndLiveHasNoLength() {
        XCTAssertNil(WebAudioRules.info(state(artwork: "data:image/png;base64,AAA"), pageTitle: "", host: "h").artworkURL)
        XCTAssertNil(WebAudioRules.info(state(artwork: "javascript:alert(1)"), pageTitle: "", host: "h").artworkURL)
        let live = WebAudioRules.info(state(duration: nil, live: true), pageTitle: "Radio", host: "h")
        XCTAssertTrue(live.isLive)
        XCTAssertNil(live.duration)
    }
}
