import XCTest
@testable import MediaLogic

/// The full-screen player's extras (Logen 2026-11-19: keep our player, add
/// speed, AirPlay, skip, captions and lock-screen controls).
final class VideoPlayerControlsTests: XCTestCase {
    func testSpeedsAndLabels() {
        XCTAssertEqual(VideoPlayerControls.speeds, [0.5, 1, 1.25, 1.5, 2])
        XCTAssertEqual(VideoPlayerControls.speedLabel(1), "1×")
        XCTAssertEqual(VideoPlayerControls.speedLabel(2), "2×")
        XCTAssertEqual(VideoPlayerControls.speedLabel(0.5), "0.5×")
        XCTAssertEqual(VideoPlayerControls.speedLabel(1.25), "1.25×")
    }

    func testSkipStaysInsideTheClip() {
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: 30, by: 10, duration: 60), 40)
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: 4, by: -10, duration: 60), 0, "not before the start")
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: 55, by: 10, duration: 60), 60, "not past the end")
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: 55, by: 10, duration: nil), 65, "length unknown")
        XCTAssertEqual(VideoPlayerControls.skipTarget(current: .nan, by: 10, duration: .nan), 10)
    }

    func testLiveHasNoSpeedOrSkip() {
        XCTAssertFalse(VideoPlayerControls.showsSpeedAndSkip(isLive: true))
        XCTAssertTrue(VideoPlayerControls.showsSpeedAndSkip(isLive: false))
    }

    /// Logen 2026-12-05: the jumps stay 10 s.
    func testJumpsStayTenSeconds() {
        XCTAssertEqual(VideoPlayerControls.skipSeconds, 10)
    }

    /// Rule 1: where nothing pages, a plain sideways swipe seeks. Rule 2:
    /// where a pager is, hold then slide. A live stream and a zoomed-in
    /// clip get no seek gesture.
    func testSwipeSeekModeByPlace() {
        XCTAssertEqual(VideoPlayerControls.swipeSeekMode(isLive: false, canPage: false, zoomed: false), .plain)
        XCTAssertEqual(VideoPlayerControls.swipeSeekMode(isLive: false, canPage: true, zoomed: false), .holdThenSlide)
        XCTAssertEqual(VideoPlayerControls.swipeSeekMode(isLive: true, canPage: false, zoomed: false), .off)
        XCTAssertEqual(VideoPlayerControls.swipeSeekMode(isLive: true, canPage: true, zoomed: false), .off)
        XCTAssertEqual(VideoPlayerControls.swipeSeekMode(isLive: false, canPage: false, zoomed: true), .off, "a drag pans")
        XCTAssertEqual(VideoPlayerControls.swipeSeekHold, 0.3)
    }

    /// A full-width swipe moves 90 s, or the whole clip when it is shorter,
    /// and never lands outside the clip.
    func testSwipeSeekTarget() {
        let t = VideoPlayerControls.swipeSeekTarget
        XCTAssertEqual(t(30, 200, 400, 600), 75, "half the width = 45 s")
        XCTAssertEqual(t(30, -100, 400, 600), 7.5)
        XCTAssertEqual(t(30, -400, 400, 600), 0, "not before the start")
        XCTAssertEqual(t(5, 100, 400, 20), 10, "a 20 s clip spans the width")
        XCTAssertEqual(t(5, 400, 400, 20), 20, "not past the end")
        XCTAssertEqual(t(5, 400, 400, nil), 95, "length unknown: 90 s")
        XCTAssertEqual(t(5, 400, 0, 60), 5, "no width, no move")
        XCTAssertEqual(t(.nan, 200, 400, .nan), 45)
    }

    /// The pill while sliding: how far, then where it lands of how long.
    func testSwipeSeekLabels() {
        XCTAssertEqual(VideoPlayerControls.seekDeltaLabel(from: 30, to: 42), "+0:12")
        XCTAssertEqual(VideoPlayerControls.seekDeltaLabel(from: 75, to: 3), "−1:12")
        XCTAssertEqual(VideoPlayerControls.seekDeltaLabel(from: 10, to: 10), "+0:00")
        XCTAssertEqual(VideoPlayerControls.seekPositionLabel(42, duration: 63), "0:42 / 1:03")
        XCTAssertEqual(VideoPlayerControls.seekPositionLabel(42, duration: nil), "0:42")
        XCTAssertEqual(VideoPlayerControls.clock(3725), "1:02:05")
        XCTAssertEqual(VideoPlayerControls.clock(.nan), "0:00")
    }

    /// The player bar's clock: m:ss under an hour, h:mm:ss from an hour up (Logen: 70:00 must read 1:10:00).
    func testClockSwitchesToHoursAtOneHour() {
        XCTAssertEqual(VideoPlayerControls.clock(3599), "59:59")
        XCTAssertEqual(VideoPlayerControls.clock(3600), "1:00:00")
        XCTAssertEqual(VideoPlayerControls.clock(4200), "1:10:00")
    }

    /// A live stream shows a LIVE badge where the time and the dead
    /// scrubber were.
    func testLiveHidesTheTimeline() {
        XCTAssertFalse(VideoPlayerControls.showsTimeline(isLive: true))
        XCTAssertTrue(VideoPlayerControls.showsTimeline(isLive: false))
    }

    /// The music player stands aside while a clip holds the lock screen, and
    /// the shared player goes back to 1× wherever full screen lets it go.
    func testLockScreenHandOffAndSpeedReset() throws {
        let music = try source("HavenApp/Services/MusicPlayerService.swift")
        let commands = try XCTUnwrap(music.range(of: "private func configureRemoteCommands() {"))
        let handlers = music[commands.upperBound...].prefix(2000)
        XCTAssertEqual(handlers.components(separatedBy: "guard !VideoNowPlaying.isActive else { return .commandFailed }").count - 1, 6,
                       "every music command handler stands aside")
        XCTAssertTrue(music.contains("func updateNowPlaying() {\n        guard !VideoNowPlaying.isActive else { return }"))
        for path in ["HavenApp/Views/VideoPlayer/FullScreenVideoPlayer.swift", "HavenApp/Views/VideoPlayer/PiPManager.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("player.defaultRate = 1"), path)
            XCTAssertTrue(text.contains("VideoNowPlaying.shared.end(player: player)"), path)
        }
    }

    /// Tron's #2255 review: a clip closed while it loads never takes the
    /// lock screen, and the music works its buttons out again on hand-back
    /// instead of getting a stale snapshot.
    func testClosedWhileLoadingAndFreshMusicButtons() throws {
        let full = try source("HavenApp/Views/VideoPlayer/FullScreenVideoPlayer.swift")
        for path in ["            show(cachedPlayer)\n", "        show(meshPlayer)\n"] {
            XCTAssertTrue(full.contains(path), "both the URL and the mesh path check after their await: \(path)")
        }
        XCTAssertTrue(full.contains("switch FullScreenTurn.ready(onScreen: visit.onScreen,"))
        XCTAssertTrue(full.contains("case .standDown: standDown(prepared)"))
        XCTAssertEqual(full.components(separatedBy: "prepared.play()").count - 1, 1, "started in one place, after the check")
        let standDown = try XCTUnwrap(full.range(of: "private func standDown(_ prepared: AVPlayer) {"))
        let body = full[standDown.upperBound...].prefix(600)
        XCTAssertTrue(body.contains("prepared.isMuted = true"), "the feed card stays muted")
        XCTAssertTrue(body.contains("AudioSessionManager.shared.enableMixingWithOthers()"), "other apps get their audio back")
        let now = try source("HavenApp/Services/VideoNowPlaying.swift")
        XCTAssertFalse(now.contains("savedEnabled"))
        XCTAssertTrue(now.contains("MusicPlayerService.shared.refreshRemoteCommandStates()"))
        let music = try source("HavenApp/Services/MusicPlayerService.swift")
        XCTAssertEqual(music.components(separatedBy: "nextTrackCommand.isEnabled").count - 1, 1,
                       "Next is set in one place, which stands aside while a clip holds the lock screen")
        XCTAssertTrue(music.contains("func refreshRemoteCommandStates() {\n        guard !VideoNowPlaying.isActive else { return }"))
    }

    /// L8: the lock screen named a live sheet "Video".
    func testLockScreenTitleForALiveStreamIsItsTitle() {
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: true, streamTitle: "Bitcoin Talk"), "Bitcoin Talk")
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: true, streamTitle: "  Bitcoin Talk \n"), "Bitcoin Talk")
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: true, streamTitle: nil), "Live")
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: true, streamTitle: "  "), "Live")
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: false, streamTitle: nil), "Video")
        XCTAssertEqual(VideoPlayerControls.nowPlayingTitle(isLive: false, streamTitle: "ignored"), "Video")
    }

    /// L8: lock-screen Play on a live stream was a bare play(), which sat on
    /// a stale buffer; it goes through the player's rejoin like its own Play.
    func testLockScreenPlayOnALiveStreamRejoins() throws {
        let now = try source("HavenApp/Services/VideoNowPlaying.swift")
        XCTAssertFalse(now.contains("add(center.playCommand) { $0.play() }"))
        XCTAssertTrue(now.contains("add(center.playCommand) { VideoNowPlaying.shared.play($0) }"))
        XCTAssertTrue(now.contains("VideoNowPlaying.shared.play($0) : $0.pause()"), "toggle plays the same way")
        XCTAssertTrue(now.contains("if let resume { resume(player) } else { player.play() }"))
        let full = try source("HavenApp/Views/VideoPlayer/FullScreenVideoPlayer.swift")
        XCTAssertTrue(full.contains("VideoPlaybackService.shared.rejoinLive($0, sourceURL: url)"))
        XCTAssertEqual(full.components(separatedBy: "title: nowPlayingTitle, isLive: isLive, resume: liveResume)").count - 1, 1,
                       "show(), which the URL and the mesh path both use, hands the lock screen the title and the rejoin")
        XCTAssertFalse(full.contains("static let nowPlayingTitle"))
        let sheet = try source("HavenApp/Views/Live/LiveStreamPlayerView.swift")
        XCTAssertTrue(sheet.contains("liveTitle: stream.title"))
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
