import XCTest
@testable import MediaLogic

/// Live streams, clips and the media viewer: the signer notice, words back
/// from a failed zap, one sound at a time, and "Copied" only when it is.
final class LiveAndClipLeftoversTests: XCTestCase {
    // MARK: Live streams

    func testLiveChatAndClipsShowTheSignerNotice() throws {
        let bridge = try source("Services/NIP46/NIP46Service+Bridge.swift")
        let line = try XCTUnwrap(bridge.components(separatedBy: "\n").first { $0.contains("let userActionKinds: Set<Int>") })
        let list = try XCTUnwrap(line.components(separatedBy: "= [").last?.components(separatedBy: "]").first)
        let kinds = Set(list.components(separatedBy: ", ").compactMap(Int.init))
        XCTAssertTrue(kinds.isSuperset(of: [1, 7, 1311, 34236]), "\(kinds)")
        XCTAssertTrue(kinds.isDisjoint(with: [22242, 24242, 27235]), "background work asks nothing")
    }

    func testAFailedLiveZapGivesTheWordsBack() throws {
        let player = try flat("Views/Live/LiveStreamPlayerView.swift")
        let zap = try XCTUnwrap(player.components(separatedBy: "private func sendZap(").last)
        XCTAssertTrue(zap.contains("let words = sheetComment.isEmpty ? draft : sheetComment"))
        XCTAssertTrue(zap.contains("draft = UnsentWords.back(words, typedSince: draft)"))
        XCTAssertTrue(zap.contains("isQuiet != true else { return }"), "sent and waiting: nothing comes back")
        XCTAssertTrue(zap.contains("if !sheetComment.isEmpty { draft = UnsentWords.back(sheetComment, typedSince: draft) } noLightningAddress = true"))
    }

    func testOneClipWithSoundAtATime() {
        let clips = [(key: "a", playing: true, muted: false), (key: "b", playing: true, muted: true),
                     (key: "c", playing: false, muted: false), (key: "d", playing: true, muted: false)]
        XCTAssertEqual(VideoCacheRules.silenced(clips, starting: "d"), ["a"])
        XCTAssertEqual(VideoCacheRules.silenced(clips, starting: nil), ["a", "d"])
    }

    func testEveryStartWithSoundStopsTheOthers() throws {
        XCTAssertTrue(try flat("Services/VideoPlaybackService.swift")
            .contains("if !muted && starts { VideoPlayerCache.shared.pauseOthers(than: player) }"))
        XCTAssertTrue(try flat("Views/VideoPlayer/FullScreenVideoPlayer.swift")
            .contains("if !prepared.isMuted { VideoPlayerCache.shared.pauseOthers(than: prepared) } prepared.play()"))
        XCTAssertTrue(try flat("Views/VideoPlayer/InlineFeedVideoPlayer.swift").contains("on: player, starts: isPlaying)"))
        XCTAssertTrue(try flat("Views/Live/LiveStreamPlayerView.swift").contains("VideoPlayerCache.shared.pauseOthers(than: miniPlayer ?? stream.streamingURL"))
    }

    // MARK: Media viewer

    func testCopiedIsSaidOnlyWhenAServerHasIt() throws {
        func outcome(_ asked: Int, _ took: Int) -> MediaCopyOutcome { MediaCopyOutcome(saved: (asked, took)) }
        XCTAssertEqual(outcome(2, 2).message, "Copied to your media servers")
        XCTAssertEqual(outcome(3, 1).message, "Copied to 1 of 3 media servers")
        XCTAssertTrue(outcome(3, 1).onServers)
        for bad in [outcome(2, 0), outcome(0, 0), MediaCopyOutcome(saved: nil)] {
            XCTAssertFalse(bad.onServers)
            XCTAssertFalse(bad.message.contains("Copied"))
        }
        XCTAssertTrue(outcome(2, 0).message.hasPrefix("Saved in this vault only"))
        let viewer = try flat("Views/MediaViewer/FeedMediaViewer+Actions.swift")
        XCTAssertFalse(viewer.contains("\"Copied to your media servers\""))
        XCTAssertTrue(viewer.contains("if copy.onServers { isOnMirror = true }"))
    }

    // MARK: Source

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    /// Code only, one space between tokens.
    private func flat(_ path: String) throws -> String {
        try source(path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") }.joined(separator: " ")
    }
}
