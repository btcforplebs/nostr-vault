import XCTest
@testable import MediaLogic

/// Who a live stream shows as live, over the cases the web and Android share
/// (`live-host-cases.json` and `live-service-cases.json` in `web-vault/test`), and what the live lists do with it.
final class LiveHostTests: XCTestCase {
    private let a = LiveTestPerson(0xA11CE), b = LiveTestPerson(0xB0B), c = LiveTestPerson(0xCA401)
    private let now: Int64 = 1_900_000_000

    private func heard(_ raw: [String: Any]) throws -> LiveAnnouncement { try XCTUnwrap(LiveAnnouncement(raw)) }
    private func named(_ person: LiveTestPerson, _ role: String = "Host", _ proof: String...) -> [String] {
        ["p", person.pubkey, "", role] + proof
    }

    func testTheSharedCases() throws {
        try check("live-host-cases.json", count: 23)
        try check("live-service-cases.json", count: 4)
    }

    private func check(_ name: String, count: Int) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../web-vault/test/\(name)").standardized
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let cases = try XCTUnwrap(json["cases"] as? [[String: Any]])
        XCTAssertEqual(cases.count, count)
        for one in cases {
            let name = try XCTUnwrap(one["name"] as? String), event = try XCTUnwrap(one["event"] as? [String: Any])
            XCTAssertEqual(try heard(event).checked()?.host, one["host"] as? String, name)
        }
    }

    func testTheServices() {
        XCTAssertEqual(LiveHost.services.values.sorted(), ["letsfo.com", "shosho.live", "streamroad.money", "zap.stream"])
        for service in LiveHost.services.keys {
            XCTAssertEqual(LiveHost.host(signer: service, tags: [named(a)]), a.pubkey)
            XCTAssertEqual(LiveHost.host(signer: service, tags: [named(a, "Speaker")]), service)
        }
        XCTAssertEqual(LiveHost.host(signer: c.pubkey, tags: [named(a)]), c.pubkey)
    }

    /// Every character NIP-01 escapes, and some it doesn't.
    func testTheIdCoversTextWithEscapes() throws {
        var raw = a.stream(at: now, [["title", "plain"]])
        raw["content"] = "changed"
        XCTAssertNil(try heard(raw).checked())
        XCTAssertNotNil(try heard(a.stream(at: now, content: "é 🔴 / \" \\ \n \r \t \u{8} \u{C} \u{1} \u{1F} \u{7F} \u{2028}")).checked())
    }

    // MARK: Following, Global and the dashboard

    func testSomeoneElsesStreamBringsNobodyInAndTheirProofDoes() throws {
        let claim = try heard(c.stream(at: now, [named(a)]))
        let agreed = try heard(c.stream(at: now, [named(a, "Host", a.proof(for: c))]))
        XCTAssertNil(claim.checked(by: [a.pubkey], blocked: []))
        XCTAssertEqual(agreed.checked(by: [a.pubkey], blocked: [])?.host, a.pubkey)
        XCTAssertEqual(claim.checked(by: [c.pubkey], blocked: [])?.host, c.pubkey, "you follow who signed it")
        XCTAssertEqual(claim.checked(by: nil, blocked: [])?.host, c.pubkey, "everyone: under its signer")
        let guest = try heard(c.stream(at: now, [named(a, "Speaker", a.proof(for: c))]))
        XCTAssertNil(guest.checked(by: [a.pubkey], blocked: []), "a followed guest doesn't make it theirs")
    }

    func testABlockOnTheSignerOrTheNamedHostHidesIt() throws {
        for tag in [named(a), named(a, "Host", a.proof(for: c))] {
            let stream = try heard(c.stream(at: now, [tag]))
            for people in [nil, [a.pubkey, c.pubkey]] as [Set<String>?] {
                XCTAssertNotNil(stream.checked(by: people, blocked: [b.pubkey]))
                XCTAssertNil(stream.checked(by: people, blocked: [a.pubkey]))
                XCTAssertNil(stream.checked(by: people, blocked: [c.pubkey]))
            }
        }
    }

    func testABadSignatureEntersNoList() throws {
        var raw = a.stream(at: now - 60)
        raw["sig"] = b.stream(at: now - 60)["sig"]
        XCTAssertNil(try heard(raw).checked(by: [a.pubkey], blocked: []))
        XCTAssertNil(try heard(raw).checked(by: nil, blocked: []))
        XCTAssertEqual(LiveNow.checked([raw], now: now), [])
        var book = LiveStatusBook()
        XCTAssertFalse(book.ingest(try heard(raw), at: now))
        XCTAssertEqual(book.liveHosts(at: now), [])
    }

    /// The Live tab's stream says who counts; a note's says who it names.
    func testAStreamInAListAndInANote() throws {
        let event = try XCTUnwrap(heard(c.stream(at: now, [named(a)])).checked())
        let listed = try XCTUnwrap(LiveStream(event))
        XCTAssertEqual([listed.authorPubkey, listed.hostPubkey, listed.namedHost], [c.pubkey, c.pubkey, a.pubkey])
        XCTAssertTrue(listed.isBlocked([a.pubkey]))
        XCTAssertTrue(listed.isBlocked([c.pubkey]))
        XCTAssertFalse(listed.isBlocked([b.pubkey]))
        let quoted = LiveStream(id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, tags: event.tags)
        XCTAssertEqual(quoted?.hostPubkey, a.pubkey)
    }

    // MARK: The ring

    func testTheRing() throws {
        func ring(_ raw: [String: Any], blocked: Set<String> = []) throws -> Set<String> {
            var book = LiveStatusBook()
            _ = book.ingest(try heard(raw), at: now)
            return book.liveHosts(at: now, blocked: blocked)
        }
        let claim = c.stream(at: now - 60, [named(a)])
        let agreed = c.stream(at: now - 60, [named(a, "Host", a.proof(for: c)), named(b, "Speaker", b.proof(for: c))])
        XCTAssertEqual(try ring(claim), [c.pubkey])
        XCTAssertEqual(try ring(agreed), [a.pubkey], "the live host only, never a guest")
        for blocked in [a, c] {
            XCTAssertEqual(try ring(claim, blocked: [blocked.pubkey]), [])
            XCTAssertEqual(try ring(agreed, blocked: [blocked.pubkey]), [])
        }
        var book = LiveStatusBook()
        XCTAssertTrue(book.ingest(try heard(agreed), at: now))
        XCTAssertNotNil(book.liveEvent(hostedBy: a.pubkey, at: now))
        XCTAssertNil(book.liveEvent(hostedBy: a.pubkey, at: now, blocked: [c.pubkey]))
        XCTAssertFalse(book.ingest(try heard(agreed), at: now), "the same one from another relay")
        XCTAssertTrue(book.ingest(try heard(c.stream(at: now - 30, status: "ended", [named(a)])), at: now))
        XCTAssertEqual(book.liveHosts(at: now), [])
    }

    // MARK: The widget

    func testTheWidget() {
        let claim = c.stream(at: now - 60, [named(a)]), own = a.stream(at: now - 90)
        let old = a.stream(d: "old", at: now - 2 * 3600)
        let events = LiveNow.checked([claim, own, own, old], now: now)
        XCTAssertEqual(events.map(\.host), [c.pubkey, a.pubkey])
        XCTAssertEqual(LiveNow.pick(events, follows: [a.pubkey], blocked: [], now: now).map(\.host), [a.pubkey])
        XCTAssertEqual(LiveNow.pick(events, follows: [c.pubkey], blocked: [a.pubkey], now: now), [])
    }

    // MARK: Your web

    private func sessions(_ raw: [String: Any], blocked: Set<String> = []) throws -> [WotLiveSession] {
        WotLiveSessions.streams([try XCTUnwrap(heard(raw).checked())], wot: [a.pubkey, b.pubkey], blocked: blocked, now: now)
    }

    func testYourWebShowsAHostSomeoneElseNamesOnlyWithTheirProof() throws {
        XCTAssertEqual(try sessions(c.stream(at: now, [named(a)])), [])
        XCTAssertEqual(try sessions(b.stream(at: now, [named(a)])).map(\.members), [[b.pubkey]])
        let agreed = c.stream(at: now, [named(a, "Host", a.proof(for: c))])
        XCTAssertEqual(try sessions(agreed).map(\.members), [[a.pubkey]])
        XCTAssertEqual(try sessions(agreed).first?.stream?.hostPubkey, a.pubkey)
        XCTAssertEqual(try sessions(b.stream(at: now, [named(a)]), blocked: [a.pubkey]), [], "it names someone you blocked")
        XCTAssertEqual(try sessions(agreed, blocked: [c.pubkey]), [], "someone you blocked signed it")
    }

    func testAGuestIsAMemberOnlyWithTheirOwnProof() throws {
        func members(_ proof: String..., blocked: Set<String> = []) throws -> [String]? {
            let session = try sessions(a.stream(at: now, [["p", b.pubkey, "", "Speaker"] + proof]), blocked: blocked).first
            XCTAssertEqual(session?.headcount, 2)
            return session?.members
        }
        XCTAssertEqual(try members(), [a.pubkey])
        XCTAssertEqual(try members(c.proof(for: a)), [a.pubkey], "someone else's")
        XCTAssertEqual(try members(b.proof(for: a, d: "other")), [a.pubkey], "for another stream")
        XCTAssertEqual(try members(b.proof(for: a)), [a.pubkey, b.pubkey])
        XCTAssertEqual(try members(b.proof(for: a), blocked: [b.pubkey]), [a.pubkey])
    }

    func testTenGuestProofsAreCheckedPerEvent() {
        let guests = (1...11).map { LiveTestPerson($0) }
        let tags = [["d", "show"]] + guests.map { named($0, "Speaker", $0.proof(for: c)) }
        let proven = LiveHost.provenGuests(guests.map(\.pubkey), signer: c.pubkey, tags: tags)
        XCTAssertEqual(proven, Set(guests.prefix(10).map(\.pubkey)))
    }
}
