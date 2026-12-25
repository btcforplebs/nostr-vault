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

    func testWithNothingSavedHereEveryRelayMustSayNone() {
        func read(_ answered: Int, all: Bool, draft: Bool = false, listed: Bool? = false, known: Bool = false) -> PodcastShowReading {
            .missing(answered: answered, confirmedNone: all, hasDraft: draft, listed: listed, known: known)
        }
        XCTAssertEqual(read(3, all: true), .notOut)
        XCTAssertEqual(read(2, all: false), .unread, "the silent relay may hold the show")
        XCTAssertEqual(read(1, all: false, draft: true), .notOut, "an unfinished setup can go on with a relay down")
        XCTAssertEqual(read(0, all: false, draft: true), .unread, "offline")
        for draft in [true, false] {
            XCTAssertEqual(read(3, all: true, draft: draft, listed: true), .unread, "your list names it")
            XCTAssertEqual(read(3, all: true, draft: draft, listed: nil), .unread, "your list couldn't be read")
            XCTAssertEqual(read(3, all: true, draft: draft, known: true), .unread, "seen out before")
        }
    }

    func testAMissingProfileIsOnlyBelievedFromTheRelaysHoldingTheShow() {
        XCTAssertTrue(PodcastShowReading.hasNoProfile(showFrom: ["a"], profileAnsweredBy: ["a", "b"], ahead: false))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: ["a", "c"], profileAnsweredBy: ["a", "b"], ahead: false))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: ["a"], profileAnsweredBy: ["a"], ahead: true))
        XCTAssertFalse(PodcastShowReading.hasNoProfile(showFrom: [], profileAnsweredBy: ["a"], ahead: false))
    }
}
