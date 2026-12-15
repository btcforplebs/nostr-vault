import XCTest

/// Logen 63bd0950: on a playing feed video the time pill, PiP, full-screen
/// and sound buttons and the progress line fade out 3 s after play; a tap on
/// the clip brings them back, a touch on a control restarts the 3 s, and
/// while paused they stay up.
final class InlineVideoOverlayFadeTests: XCTestCase {
    private func inline() throws -> String {
        flat(try source("HavenApp/Views/VideoPlayer/InlineFeedVideoPlayer.swift"))
    }

    func testTheOverlayHidesOnlyWhilePlaying() throws {
        let s = try inline()
        XCTAssertTrue(s.contains("private var overlayVisible: Bool { controlsShown }"))
        XCTAssertTrue(s.contains("guard !isPlaying else { return } withAnimation(Motion.fade) { controlsShown = true }"),
                      "a pause that lasts brings them back and keeps them up")
        XCTAssertTrue(s.contains(".opacity(overlayVisible ? 1 : 0) .allowsHitTesting(overlayVisible)"),
                      "hidden controls take no taps, so a tap reaches the clip")
        XCTAssertTrue(s.contains("static let hideAfter: TimeInterval = 3.0"))
        XCTAssertTrue(s.contains("if playing { if controlsShown { scheduleControlsHide() } else { hideControlsWork?.cancel() } }"),
                      "play starts the 3 s; a loop's restart leaves faded controls faded")
        XCTAssertTrue(s.contains("guard isPlaying else { return } withAnimation(Motion.fade) { controlsShown = false }"))
    }

    func testATapOnAFadedPlayingClipBringsThemBackFirst() throws {
        let s = try inline()
        let reveal = try XCTUnwrap(s.range(of: "if isPlaying && !controlsShown { touchedControls() }"))
        let play = try XCTUnwrap(s.range(of: "else if playsOnTap && !isPlaying, let player {"))
        XCTAssertLessThan(reveal.lowerBound, play.lowerBound)
    }

    func testEveryControlRestartsTheTimer() throws {
        let s = try inline()
        XCTAssertTrue(s.contains("Button(action: { touchedControls(); startPiP() })"))
        XCTAssertTrue(s.contains("Button(action: { touchedControls(); onTap() })"))
        XCTAssertTrue(s.contains("Button(action: { touchedControls(); toggleMute() })"))
        XCTAssertTrue(s.contains("VideoScrubber(player: player, onScrub: touchedControls)"))
    }

    /// Code only, one space between tokens: comments and indentation dropped.
    private func flat(_ s: String) -> String {
        s.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }
            .joined(separator: " ")
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
