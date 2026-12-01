import JavaScriptCore
import XCTest
@testable import MediaLogic

/// Audio plan B9 PR 1: the page media driver, run in JavaScriptCore on small
/// fixture pages (a fake `document` with `<audio>` / `<video>` elements,
/// frames and a Media Session), the way the browsers run it.
final class WebMediaDriverTests: XCTestCase {
    /// A fixture page: `media` and `frames` are JS object literals.
    private func page(_ media: String, frames: String = "[]", session: String = "null",
                      title: String = "Page title") -> JSContext {
        let context = JSContext()!
        context.exceptionHandler = { _, error in XCTFail("JS: \(error?.toString() ?? "?")") }
        context.evaluateScript("""
        function el(o) {
          var m = { tagName: o.tag || 'AUDIO', paused: o.paused !== false, ended: !!o.ended,
                    currentTime: o.t || 0, duration: o.d === undefined ? NaN : o.d,
                    played: { length: o.played ? 1 : 0 }, plays: 0, pauses: 0 };
          m.play = function () { m.plays++; m.paused = false; return { then: function () {} }; };
          m.pause = function () { m.pauses++; m.paused = true; };
          return m;
        }
        function doc(media, frames, title) {
          return { title: title, querySelectorAll: function (q) {
            return q === 'audio,video' ? media : frames; } };
        }
        var media = \(media).map(el);
        var frames = \(frames);
        var document = doc(media, frames.map(function (f) {
          if (f.crossOrigin) return { get contentDocument() { throw new Error('cross-origin'); } };
          return { contentDocument: doc(f.media.map(function (o) { var m = el(o); media.inner = m; return m; }), [], '') };
        }), \(title.debugDescription));
        var navigator = { mediaSession: { metadata: \(session) } };
        """)
        return context
    }

    private func run(_ context: JSContext, _ command: WebMediaDriver.Command, _ seconds: Double? = nil,
                     file: StaticString = #filePath, line: UInt = #line) -> WebMediaDriver.State {
        let json = context.evaluateScript(WebMediaDriver.expression(command, seconds))?.toString() ?? ""
        guard let state = WebMediaDriver.State.decode(json) else {
            XCTFail("not a state: \(json)", file: file, line: line)
            return WebMediaDriver.State(found: false, playing: false, hasPlayed: false, currentTime: 0, duration: nil,
                                        live: false, kind: nil, title: "", artist: "", album: "", artwork: nil,
                                        mediaCount: 0, crossOriginFrames: 0)
        }
        return state
    }

    func testPageWithNothingToPlay() {
        let state = run(page("[]"), .state)
        XCTAssertFalse(state.found)
        XCTAssertFalse(state.hasPlayed, "minimize closes this page")
        XCTAssertEqual(state.title, "Page title")
    }

    func testPlayingElementWinsAndReadsMediaSession() {
        let context = page("[{t: 50, d: 300, played: true}, {paused: false, t: 12, d: 1800}]",
                           session: "{title: 'Episode 12', artist: 'The Show', album: 'Season 2', artwork: [{src: 'https://a/s.jpg', sizes: '96x96'}, {src: 'https://a/l.jpg', sizes: '512x512'}]}")
        let state = run(context, .state)
        XCTAssertTrue(state.playing)
        XCTAssertEqual(state.currentTime, 12)
        XCTAssertEqual(state.duration, 1800)
        XCTAssertEqual(state.kind, "audio")
        XCTAssertEqual(state.title, "Episode 12")
        XCTAssertEqual(state.artist, "The Show")
        XCTAssertEqual(state.album, "Season 2")
        XCTAssertEqual(state.artwork, "https://a/l.jpg", "the largest art")
        XCTAssertEqual(state.mediaCount, 2)
        XCTAssertTrue(state.canSeek)
    }

    func testPausedFromThePillIsStillFoundAndPlays() {
        let context = page("[{t: 0, d: 60}, {t: 400, d: 1800, played: true}]")
        XCTAssertTrue(run(context, .state).hasPlayed)
        let after = run(context, .play)
        XCTAssertTrue(after.playing)
        XCTAssertEqual(after.currentTime, 400, "the one played furthest, not the first")
        XCTAssertEqual(context.evaluateScript("media[1].plays")?.toInt32(), 1)
        XCTAssertEqual(context.evaluateScript("media[0].plays")?.toInt32(), 0)
        XCTAssertFalse(run(context, .pause).playing)
    }

    func testNeverPlayedElementIsNotPlayedByTheApp() {
        let context = page("[{t: 0, d: 60}]")
        XCTAssertFalse(run(context, .play).found)
        XCTAssertEqual(context.evaluateScript("media[0].plays")?.toInt32(), 0)
    }

    func testSkipStaysInsideTheEpisode() {
        let context = page("[{paused: false, t: 10, d: 100}]")
        XCTAssertEqual(run(context, .seekBy, -15).currentTime, 0)
        XCTAssertEqual(run(context, .seekBy, 30).currentTime, 30)
        XCTAssertEqual(run(context, .seekBy, 500).currentTime, 100)
        XCTAssertEqual(run(context, .seekTo, 42).currentTime, 42)
        XCTAssertEqual(run(context, .seekBy, .nan).currentTime, 42, "no number, no seek")
    }

    func testLiveHasNoSeek() {
        let context = page("[{paused: false, t: 900, d: Infinity}]")
        let state = run(context, .seekBy, -15)
        XCTAssertTrue(state.live)
        XCTAssertNil(state.duration)
        XCTAssertEqual(state.currentTime, 900)
        XCTAssertFalse(state.canSeek)
    }

    func testVideoPageIsReportedAsVideo() {
        let state = run(page("[{tag: 'VIDEO', paused: false, t: 5, d: 600}]"), .state)
        XCTAssertEqual(state.kind, "video", "sound only in the pill (Logen 2026-12-01)")
    }

    func testSameOriginFramesAreSearchedAndCrossOriginCounted() {
        let context = page("[]", frames: "[{media: [{paused: false, t: 3, d: 90}]}, {crossOrigin: true}]")
        let state = run(context, .pause)
        XCTAssertTrue(state.found)
        XCTAssertFalse(state.playing)
        XCTAssertEqual(state.crossOriginFrames, 1)
        XCTAssertEqual(context.evaluateScript("media.inner.pauses")?.toInt32(), 1)
    }

    func testFunctionBodyForContentWorldCallsTheSameScript() {
        XCTAssertTrue(WebMediaDriver.functionBody.hasPrefix("return (\n(function (cmd, arg)") ||
                      WebMediaDriver.functionBody.hasPrefix("return ((function (cmd, arg)"))
        XCTAssertTrue(WebMediaDriver.functionBody.hasSuffix(")(cmd, arg);"))
        XCTAssertEqual(WebMediaDriver.arguments(.seekBy, 30)["cmd"] as? String, "seekBy")
        XCTAssertTrue(WebMediaDriver.arguments(.state)["arg"] is NSNull)
    }

    func testScriptFitsTheKotlinRawString() {
        XCTAssertFalse(WebMediaDriver.source.contains("$"))
        XCTAssertFalse(WebMediaDriver.source.contains("\"\"\""))
    }
}
