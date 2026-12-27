import XCTest
@testable import MediaLogic

/// Video pages, feed clips, picture in picture and the audio file viewer.
final class VideoPagesTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private let a = URL(string: "https://x.example/a.mp4")!
    private let b = URL(string: "https://x.example/b.mp4")!
    private let c = URL(string: "https://x.example/c.mp4")!
    private let d = URL(string: "https://x.example/d.mp4")!

    /// The next page appears before the last one goes.
    func testTheNextPageKeepsItsTurn() {
        XCTAssertFalse(FullScreenTurn.handsBack(active: b, mine: a))
        XCTAssertTrue(FullScreenTurn.handsBack(active: a, mine: a))
        XCTAssertTrue(FullScreenTurn.handsBack(active: nil, mine: a))
    }

    func testAReadyPlayerPlaysOnlyInItsTurn() {
        XCTAssertEqual(FullScreenTurn.ready(onScreen: true, isMine: true), .play)
        XCTAssertEqual(FullScreenTurn.ready(onScreen: true, isMine: false), .wait)
        XCTAssertEqual(FullScreenTurn.ready(onScreen: false, isMine: true), .standDown)
        XCTAssertEqual(FullScreenTurn.ready(onScreen: false, isMine: false), .standDown)
    }

    /// A pager builds the next page early. Its player would take the turn, so
    /// the clip being watched stood still while the next one played unseen.
    func testOnlyThePageOnScreenGetsAPlayer() throws {
        let page = #"if isOnScreen \{\s*FullScreenVideoPlayer\("#
        for viewer in ["Views/MediaViewer/FeedMediaViewer.swift", "Views/MediaGallery/MediaGalleryViewer.swift"] {
            let text = try source(viewer)
            XCTAssertEqual(text.components(separatedBy: "FullScreenVideoPlayer(").count - 1, 1, viewer)
            XCTAssertNotNil(text.range(of: page, options: .regularExpression), viewer)
        }
        XCTAssertTrue(try source("Views/MediaViewer/FeedMediaPager.swift").contains("isOnScreen: url == selection"))
        // Feed > Media pages across notes, so it says which note is showing.
        XCTAssertTrue(try source("Views/Feed/FeedView+RootContent.swift").contains("isOnScreen: noteId == selectedGridMediaNoteId"))
    }

    /// Slid away, a clip stops; it used to play on muted behind the page.
    func testAClipStopsWhenItsPageLeavesOrTheViewerCloses() throws {
        let text = try source("Views/MediaViewer/FeedMediaViewer.swift")
        let stop = #"onChange\(of: isOnScreen\)[^}]*guard !showing, isVideo, !PiPManager\.shared\.isShowing\(url\) else \{ return \}\s*VideoPlayerCache\.shared\.storedPlayer\(for: url\)\?\.pause\(\)"#
        XCTAssertNotNil(text.range(of: stop, options: .regularExpression))
        let close = #"onDisappear \{\s*guard selection != selected, !PiPManager\.shared\.isShowing\(selection\) else \{ return \}\s*VideoPlayerCache\.shared\.storedPlayer\(for: selection\)\?\.pause\(\)"#
        XCTAssertNotNil(try source("Views/MediaViewer/FeedMediaPager.swift").range(of: close, options: .regularExpression))
    }

    func testAWatchedVideoIsNeverDropped() {
        XCTAssertEqual(VideoCacheRules.evicted(order: [a, b, c, d], limit: 3, watched: { $0 == self.a }), b)
        XCTAssertEqual(VideoCacheRules.evicted(order: [a, b, c, d], limit: 3, watched: { _ in false }), a)
        XCTAssertNil(VideoCacheRules.evicted(order: [a, b, c], limit: 3, watched: { _ in false }))
        XCTAssertNil(VideoCacheRules.evicted(order: [a, b, c, d], limit: 3, watched: { _ in true }))
    }

    func testPlayAtTheEndStartsOver() {
        XCTAssertTrue(VideoPlayerControls.startsOver(current: 60, duration: 60))
        XCTAssertTrue(VideoPlayerControls.startsOver(current: 59.9, duration: 60))
        XCTAssertFalse(VideoPlayerControls.startsOver(current: 30, duration: 60))
        XCTAssertFalse(VideoPlayerControls.startsOver(current: 0, duration: 0))
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: 5, by: 15, duration: 0), 20, "length not known yet")
    }

    func testTheScreensUseTheseRules() throws {
        let full = try source("Views/VideoPlayer/FullScreenVideoPlayer.swift")
        XCTAssertTrue(full.contains("FullScreenTurn.handsBack("))
        XCTAssertTrue(full.contains("FullScreenTurn.ready("))
        XCTAssertTrue(try source("Views/VideoPlayer/VideoPlayerCache.swift").contains("PiPManager.shared.holds($0)"))
        XCTAssertTrue(try source("Views/VideoPlayer/PiPManager.swift").contains("nextInline = (layer, url, player)"))
        let clip = try source("Views/VideoPlayer/InlineFeedVideoPlayer.swift")
        XCTAssertTrue(clip.contains("if (startsPlaying || tapped) && visit.onScreen {"))
        XCTAssertTrue(clip.contains("if isStale { return setupPlayer(tapped: true) }"))
        let audio = try source("Views/AudioPlayerView.swift")
        XCTAssertTrue(audio.contains("if isPlaying && !isScrubbing {"))
        XCTAssertTrue(audio.contains("VideoPlayerControls.startsOver("))
        XCTAssertTrue(audio.contains("VideoPlayerControls.skipTarget("))
    }
}
