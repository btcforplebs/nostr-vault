import XCTest

/// Logen 12-14: with autoplay off every feed video starts from a tap, and a
/// tap on play is a choice to watch, so it plays with sound. Unmuting a
/// playing video must not pause it (the session switch stops its players).
final class InlineVideoTapSoundTests: XCTestCase {
    func testATapOnPlayUnmutesBeforePlaying() throws {
        let inline = flat(try source("HavenApp/Views/VideoPlayer/InlineFeedVideoPlayer.swift"))
        XCTAssertTrue(inline.contains("isMuted = false VideoPlaybackService.shared.setMuted(false, on: player) player.play()"),
                      "bodyTapped plays with sound")
        XCTAssertTrue(inline.contains("isMuted = false VideoPlaybackService.shared.setMuted(false, on: cachedPlayer) cachedPlayer.play()"),
                      "the tapped still plays with sound")
        XCTAssertFalse(inline.contains("setMuted(isMuted, on: player) player.play()"))
    }

    func testChangingMuteKeepsAPlayingVideoPlaying() throws {
        let service = try source("HavenApp/Services/VideoPlaybackService.swift")
        guard let start = service.range(of: "func setMuted(_ muted: Bool, on player: AVPlayer, starts: Bool = true) {"),
              let end = service.range(of: "// MARK: Candidate resolution", range: start.upperBound..<service.endIndex)
        else { return XCTFail("setMuted not found") }
        let body = String(service[start.upperBound..<end.lowerBound])
        let was = try XCTUnwrap(body.range(of: "let wasPlaying = player.timeControlStatus != .paused"))
        let branch = try XCTUnwrap(body.range(of: "if muted {"))
        let replay = try XCTUnwrap(body.range(of: "if wasPlaying { player.play() }"))
        let playback = try XCTUnwrap(body.range(of: "enablePlayback()"))
        XCTAssertLessThan(was.lowerBound, branch.lowerBound, "read before either branch switches the session")
        XCTAssertLessThan(playback.lowerBound, replay.lowerBound, "the unmute branch replays too")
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
