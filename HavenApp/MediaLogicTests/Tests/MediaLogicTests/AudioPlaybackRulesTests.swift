import XCTest
@testable import MediaLogic

/// Audio plan B2: which sources skip by seconds and play faster, the speed
/// steps, and where an episode picks up.
final class AudioPlaybackRulesTests: XCTestCase {
    func testOnlyEpisodesAndWebPagesSkipBySeconds() {
        XCTAssertTrue(AudioSource.episode(guid: "g").skipsBySeconds)
        XCTAssertTrue(AudioSource.web.skipsBySeconds)
        XCTAssertFalse(AudioSource.wavlake.skipsBySeconds)
        XCTAssertFalse(AudioSource.nostrTrack(address: "36787:ab:d").skipsBySeconds)
        XCTAssertTrue(AudioSource.episode(guid: "g").allowsSpeed)
        XCTAssertFalse(AudioSource.web.allowsSpeed, "the page driver has no speed")
        XCTAssertFalse(AudioSource.wavlake.allowsSpeed)
    }

    func testOnlyEpisodesRememberTheirPlace() {
        XCTAssertTrue(AudioSource.episode(guid: "g").remembersPosition)
        XCTAssertFalse(AudioSource.web.remembersPosition)
        XCTAssertFalse(AudioSource.wavlake.remembersPosition)
        XCTAssertFalse(AudioSource.nostrTrack(address: "a").remembersPosition)
    }

    func testSpeedStepsWrapAfterTwo() {
        XCTAssertEqual(AudioPlaybackRules.nextSpeed(after: 1), 1.25)
        XCTAssertEqual(AudioPlaybackRules.nextSpeed(after: 1.75), 2)
        XCTAssertEqual(AudioPlaybackRules.nextSpeed(after: 2), 1)
        XCTAssertEqual(AudioPlaybackRules.nextSpeed(after: 1.1), 1.25)
        XCTAssertEqual(AudioPlaybackRules.nextSpeed(after: 0.5), 1)
    }

    func testOffListSpeedPlaysAtOne() {
        XCTAssertEqual(AudioPlaybackRules.clampedSpeed(1.5), 1.5)
        XCTAssertEqual(AudioPlaybackRules.clampedSpeed(3), 1)
        XCTAssertEqual(AudioPlaybackRules.clampedSpeed(0.5), 1)
    }

    func testResumeKeepsAPlaceInTheMiddle() {
        var positions = AudioResumePositions()
        XCTAssertTrue(positions.record(id: "e", seconds: 600, duration: 3600))
        XCTAssertEqual(positions.position(for: "e"), 600)
    }

    func testResumeDropsTheFirstSecondsAndTheEnd() {
        var positions = AudioResumePositions()
        positions.record(id: "e", seconds: 600, duration: 3600)
        positions.record(id: "e", seconds: 10, duration: 3600)
        XCTAssertNil(positions.position(for: "e"), "scrubbed back to the start: start over next time")
        positions.record(id: "e", seconds: 3580, duration: 3600)
        XCTAssertNil(positions.position(for: "e"), "within 30 s of the end counts as finished")
        positions.record(id: "e", seconds: 3580, duration: 0)
        XCTAssertEqual(positions.position(for: "e"), 3580, "length not known yet: keep it")
        positions.record(id: "e", seconds: .nan, duration: nil)
        XCTAssertNil(positions.position(for: "e"))
    }

    func testFinishForgetsThePlace() {
        var positions = AudioResumePositions()
        positions.record(id: "e", seconds: 600, duration: nil)
        XCTAssertTrue(positions.finish(id: "e"))
        XCTAssertNil(positions.position(for: "e"))
        XCTAssertFalse(positions.finish(id: "e"))
    }

    func testOnlyTheNewestPlacesAreKept() {
        var positions = AudioResumePositions()
        let start = Date(timeIntervalSince1970: 1_000_000)
        for n in 0...AudioResumePositions.limit {
            positions.record(id: "e\(n)", seconds: 100, duration: nil, now: start.addingTimeInterval(Double(n)))
        }
        XCTAssertEqual(positions.entries.count, AudioResumePositions.limit)
        XCTAssertNil(positions.position(for: "e0"), "the oldest goes first")
        XCTAssertEqual(positions.position(for: "e\(AudioResumePositions.limit)"), 100)
    }

    func testPlacesSurviveARoundTrip() throws {
        var positions = AudioResumePositions()
        positions.record(id: "e", seconds: 600, duration: 3600, now: Date(timeIntervalSince1970: 5))
        let data = try JSONEncoder().encode(positions)
        XCTAssertEqual(try JSONDecoder().decode(AudioResumePositions.self, from: data), positions)
    }
}
