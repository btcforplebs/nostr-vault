import XCTest
import AVFoundation
@testable import MediaLogic

/// The composer strip's Play: where a clip plays from, and the tile following
/// the player when something outside the strip pauses it.
final class ComposeTileSourceTests: XCTestCase {
    private let fips = URL(string: "https://npub1example.fips/abc.mp4")!
    private let web = URL(string: "https://blossom.example/abc.mp4")!
    private let file = URL(fileURLWithPath: "/tmp/clip.mov")
    private let cache = URL(fileURLWithPath: "/tmp/abc.mp4")

    // MARK: Source

    func testLocalFilePlaysAsIs() {
        XCTAssertEqual(ComposeTileSource.resolve(url: file, isMeshOnly: true, cached: nil, canFetch: false), .ready(file))
    }

    func testOffMeshLinkPlaysAsIs() {
        XCTAssertEqual(ComposeTileSource.resolve(url: web, isMeshOnly: false, cached: nil, canFetch: false), .ready(web))
    }

    func testMeshLinkPlaysTheCachedCopy() {
        XCTAssertEqual(ComposeTileSource.resolve(url: fips, isMeshOnly: true, cached: cache, canFetch: true), .ready(cache))
    }

    /// Low 2: an uncached `.fips` clip is read over the mesh, not ignored.
    func testUncachedMeshLinkIsFetched() {
        XCTAssertEqual(ComposeTileSource.resolve(url: fips, isMeshOnly: true, cached: nil, canFetch: true), .fetchOverMesh)
    }

    /// Nothing to ask the mesh for: the tile says so instead of doing nothing.
    func testUncachedMeshLinkWithNoAuthorIsUnavailable() {
        XCTAssertEqual(ComposeTileSource.resolve(url: fips, isMeshOnly: true, cached: nil, canFetch: false), .unavailable)
    }

    /// A mesh-only link is never handed to the player as is: AVFoundation
    /// would send the vault's npub to DNS.
    func testMeshLinkIsNeverReadyAsIs() {
        for canFetch in [true, false] {
            XCTAssertNotEqual(ComposeTileSource.resolve(url: fips, isMeshOnly: true, cached: nil, canFetch: canFetch), .ready(fips))
        }
    }

    // MARK: Outside pause (low 3)

    func testOnlyPausedCountsAsNotPlaying() {
        XCTAssertFalse(PlayerPauseWatch.isPlaying(.paused))
        XCTAssertTrue(PlayerPauseWatch.isPlaying(.playing))
        XCTAssertTrue(PlayerPauseWatch.isPlaying(.waitingToPlayAtSpecifiedRate))
    }

    /// A real player paused by someone other than the strip (what a call or
    /// Siri does) reports not playing, so the tile goes back to Play.
    func testOutsidePauseIsReported() throws {
        let player = AVPlayer(url: try Self.silentWAV(seconds: 5))
        var reports: [Bool] = []
        let started = expectation(description: "playing")
        let paused = expectation(description: "paused")
        let watch = PlayerPauseWatch(player) { p, playing in
            XCTAssertTrue(p === player)
            reports.append(playing)
            if playing, reports.filter({ $0 }).count == 1 { started.fulfill() }
            if !playing, reports.contains(true), !reports.dropLast().contains(false) { paused.fulfill() }
        }
        player.play()
        wait(for: [started], timeout: 5)
        player.pause()
        wait(for: [paused], timeout: 5)
        XCTAssertEqual(reports.last, false)
        watch.invalidate()
    }

    /// After invalidate (the strip stopped it) nothing more is reported.
    func testInvalidatedWatchIsQuiet() throws {
        let player = AVPlayer(url: try Self.silentWAV(seconds: 5))
        var calls = 0
        let watch = PlayerPauseWatch(player) { _, _ in calls += 1 }
        watch.invalidate()
        player.play()
        player.pause()
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { drained.fulfill() }
        wait(for: [drained], timeout: 2)
        XCTAssertEqual(calls, 0)
    }

    /// A mono 16-bit 8 kHz WAV of silence, written to a temp file.
    private static func silentWAV(seconds: Int) throws -> URL {
        let rate = 8000, samples = rate * seconds, dataBytes = samples * 2
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        d.append(Data(count: dataBytes))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tile-\(UUID().uuidString).wav")
        try d.write(to: url)
        return url
    }
}
