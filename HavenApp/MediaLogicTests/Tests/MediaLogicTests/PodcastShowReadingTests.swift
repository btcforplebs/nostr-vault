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

    // MARK: - The copy a save goes on

    private typealias Profile = PodcastShowOriginal.Profile
    private let own = ["wss://a", "wss://b", "wss://c"]
    private var relays: PodcastShowReading.Relays { .init(own: own, listed: true, sent: ["wss://s"]) }

    private func copy(_ at: Int64, _ title: String = "Streets") -> PodcastShowOriginal {
        .init(tags: [["title", title], ["p", key, "cohost"]], content: "", createdAt: at, profile: profile(at))
    }

    private func profile(_ at: Int64) -> Profile { .init(content: "{}", tags: [], createdAt: at) }

    private func answer<E>(_ event: E?, by: [String], from: [String] = [], ahead: Bool = false) -> ReplaceableLookup<E> {
        .init(event: event, asked: 4, answered: by.count, answeredBy: Set(by), from: Set(from), ahead: ahead)
    }

    func testAnOldCopyFromOneRelayIsNeverSavedOver() {
        XCTAssertNil(PodcastShowReading.toSave(copy(5), relays: relays, show: answer(copy(5), by: ["wss://c", "wss://purplepag.es"]),
                                               profile: answer(profile(5), by: own), now: 100))
        XCTAssertNil(PodcastShowReading.toSave(copy(5), relays: relays, show: answer(nil, by: []), profile: answer(nil, by: []), now: 100))
    }

    func testASaveGoesOnTheNewestOfEachOnceMostRelaysAnswered() {
        let two = ["wss://a", "wss://b"]
        let newer = PodcastShowReading.toSave(copy(5), relays: relays, show: answer(copy(9, "Sand"), by: two), profile: answer(profile(8), by: two), now: 100)
        XCTAssertEqual(newer?.createdAt, 9)
        XCTAssertEqual(newer?.opened.title, "Sand")
        XCTAssertEqual(newer?.profile?.createdAt, 8)
        let older = PodcastShowReading.toSave(copy(5), relays: relays, show: answer(copy(3, "Then"), by: two), profile: answer(profile(2), by: two), now: 100)
        XCTAssertEqual(older, copy(5), "the opened copy is the newer one")
    }

    func testTheProfileMustBeKnownToo() {
        var none = copy(5)
        none.profile = nil
        func save(_ opened: PodcastShowOriginal, _ p: ReplaceableLookup<Profile>?) -> PodcastShowOriginal? {
            PodcastShowReading.toSave(opened, relays: relays, show: answer(copy(5), by: own, from: ["wss://a"]), profile: p, now: 100)
        }
        XCTAssertNil(save(copy(5), answer(nil, by: ["wss://a"])), "it has one, and it may have changed")
        var unread = none
        unread.profileUnread = true
        XCTAssertEqual(save(none, answer(nil, by: ["wss://a", "wss://c", "wss://i"])), unread, "b is silent and may have one")
        XCTAssertEqual(save(none, answer(nil, by: own + ["wss://i"])), none, "every relay says none")
        XCTAssertEqual(save(copy(5), answer(profile(5), by: own, ahead: true))?.profileUnread, true, "an edit would lose to the one dated ahead")
        // It stays off through the draft, until a profile is seen.
        XCTAssertEqual(unread.newest(with: none).profileUnread, true)
        XCTAssertNil(unread.newest(with: copy(5)).profileUnread)
        XCTAssertNil(none.newest(with: unread).profileUnread, "read again: there is none")
        XCTAssertEqual(save(none, nil), none, "as me: the owner's profile isn't read")
    }

    func testACopyDatedAheadStopsTheSave() {
        XCTAssertNil(PodcastShowReading.toSave(copy(5), relays: relays, show: answer(copy(5), by: own, ahead: true), profile: nil, now: 100))
        XCTAssertNil(PodcastShowReading.toSave(copy(5_000), relays: relays, show: answer(copy(5), by: own), profile: nil, now: 100),
                     "opened on it: the older copy isn't sent instead")
    }

    func testARelayThatIsGoneDoesntLockTheShow() {
        func save(_ own: [String], by: [String], gone: Set<String>) -> PodcastShowOriginal? {
            var a = answer(copy(9), by: by)
            a.unreachable = gone
            return PodcastShowReading.toSave(copy(5), relays: .init(own: own, listed: true, sent: ["wss://s", "wss://t"]), show: a, profile: nil, now: 100)
        }
        XCTAssertEqual(save(["wss://a", "wss://x/"], by: ["wss://a", "wss://i"], gone: ["wss://x"])?.createdAt, 9)
        XCTAssertNil(save(["wss://a", "wss://x"], by: ["wss://a", "wss://i"], gone: []), "only slow: it may hold a newer copy")
        XCTAssertNil(save(["wss://a", "wss://x"], by: ["wss://a"], gone: ["wss://x"]), "two answers in all")
        XCTAssertNil(save(["wss://a", "wss://x"], by: ["wss://i", "wss://j"], gone: ["wss://x"]), "one of its own must answer")
        XCTAssertEqual(save(["wss://x"], by: ["wss://s", "wss://t"], gone: ["wss://x"])?.createdAt, 9, "all gone: where this app sends shows")
        XCTAssertNil(save(["wss://x"], by: ["wss://i", "wss://j"], gone: ["wss://x"]))
        XCTAssertNil(save(["wss://x"], by: [], gone: ["wss://x", "wss://s", "wss://t"]), "offline")
    }

    func testAShowsWriteRelays() {
        XCTAssertEqual(PodcastShowReading.writeRelays([["r", "wss://a"], ["r", "wss://b", "read"], ["r", "wss://c", "write"], ["x", "y"], ["r"]]),
                       ["wss://a", "wss://c"])
    }

    func testTheEditorSendsNothingWhenTheShowIsNotKnown() throws {
        let publish = try AppSource.part(of: "Views/Podcasts/Publish/PodcastShowEditorView.swift", from: "private func publish()", to: "\n    }\n")
        let read = try XCTUnwrap(publish.range(of: "guard let newest = await PodcastShowDetails.reread("))
        let send = try XCTUnwrap(publish.range(of: "PodcastPublisher.publishShow("))
        XCTAssertLessThan(read.lowerBound, send.lowerBound)
    }
}
