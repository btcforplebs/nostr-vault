import XCTest
@testable import MediaLogic

/// A show that failed to load is not an empty one (lost work, A4).
final class PodcastShowReadingTests: XCTestCase {
    private let key = String(repeating: "4", count: 64)

    private func ev(_ kind: Int, _ tags: [[String]], at: Int64) -> PodcastDiscoveryEvent {
        .init(id: "\(kind)-\(at)", pubkey: key, createdAt: at, kind: kind, tags: tags, content: "")
    }

    private var good: DiscoveredNostrShow {
        PodcastNostrShowBuilder.show(pubkey: key, events: [
            ev(10154, [["title", "Streets"], ["i", "podcast:guid:keep-me"]], at: 1),
            ev(54, [["title", "One"], ["audio", "https://a/1.mp3"], ["i", "podcast:item:guid:1"]], at: 2)])
    }

    func testAFailedReloadKeepsTheShowAndItsID() {
        let nothing = PodcastNostrShowBuilder.show(pubkey: key, events: [])
        let after = PodcastNostrShowBuilder.reloaded(good, nothing, readDetails: false)
        XCTAssertEqual(after, good)
        XCTAssertEqual(after.guid, "keep-me")
    }

    func testAReloadWithOnlyEpisodesKeepsTheDetails() {
        let episodes = PodcastNostrShowBuilder.show(pubkey: key, events: [
            ev(54, [["title", "Two"], ["audio", "https://a/2.mp3"], ["i", "podcast:item:guid:2"]], at: 3)])
        let after = PodcastNostrShowBuilder.reloaded(good, episodes, readDetails: false)
        XCTAssertEqual(after.title, "Streets")
        XCTAssertEqual(after.guid, "keep-me")
        XCTAssertEqual(after.episodes.map(\.title), ["Two"])
    }

    func testAReadShowReplacesTheOldCopy() {
        let new = PodcastNostrShowBuilder.show(pubkey: key, events: [ev(10154, [["title", "Sand"]], at: 9)])
        XCTAssertEqual(PodcastNostrShowBuilder.reloaded(good, new, readDetails: true), new)
    }

    func testOnlyAShowNoRelayAndNoListKnowsIsNew() {
        XCTAssertEqual(PodcastShowReading.missing(answered: 3, listed: false, known: false), .notOut)
        XCTAssertEqual(PodcastShowReading.missing(answered: 0, listed: false, known: false), .unread, "offline")
        XCTAssertEqual(PodcastShowReading.missing(answered: 3, listed: true, known: false), .unread, "the relay holding it is down")
        XCTAssertEqual(PodcastShowReading.missing(answered: 3, listed: nil, known: false), .unread, "your list couldn't be read")
        XCTAssertEqual(PodcastShowReading.missing(answered: 3, listed: false, known: true), .unread, "seen out before")
    }

    func testAMissingProfileIsOnlyBelievedFromTheRelaysHoldingTheShow() {
        XCTAssertTrue(PodcastShowReading.hasNoProfile(showFrom: ["a"], profileAnsweredBy: ["a", "b"], ahead: false))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: ["a", "c"], profileAnsweredBy: ["a", "b"], ahead: false))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: ["a"], profileAnsweredBy: ["a"], ahead: true))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: [], profileAnsweredBy: ["a"], ahead: false))
    }
}
