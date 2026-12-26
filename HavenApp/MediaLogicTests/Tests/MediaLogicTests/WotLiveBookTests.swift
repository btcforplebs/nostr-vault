import XCTest
@testable import MediaLogic

/// What the WOT tab's live rings keep between rounds: saved people show at
/// once, and an ended stream or an empty room never keeps its ring.
final class WotLiveBookTests: XCTestCase {
    private let now: Int64 = 1_798_030_000
    private let me = LiveTestPerson(1), other = LiveTestPerson(2)
    private var host: String { me.pubkey }

    private func raw(_ d: String = "s", status: String = "live", at: Int64, ends: Int64? = nil,
                     by signer: LiveTestPerson? = nil, _ extra: [[String]] = []) -> [String: Any] {
        (signer ?? me).stream(d: d, at: at, status: status, extra + (ends.map { [["ends", "\($0)"]] } ?? []))
    }

    private func stream(_ d: String = "s", status: String = "live", at: Int64, ends: Int64? = nil,
                        by signer: LiveTestPerson? = nil) -> LiveAnnouncement {
        LiveAnnouncement(raw(d, status: status, at: at, ends: ends, by: signer))!
    }

    private func onAir(_ book: WotLiveBook, at time: Int64? = nil) -> Int {
        book.onAir(web: [host], now: time ?? now).count
    }

    func testAnEndedStreamBeatsAnOlderLiveOneInAnyOrder() {
        for order in [[0, 1], [1, 0]] {
            let events = [stream(at: now - 60), stream(status: "ended", at: now - 10)]
            var book = WotLiveBook()
            order.forEach { book.take(events[$0], now: now) }
            XCTAssertEqual(onAir(book), 0)
            XCTAssertEqual(book.streams.count, 1, "the ended one is kept, so a slow relay can't bring it back")
        }
    }

    func testOnlyHostsOnYourWebAreOnAir() {
        var book = WotLiveBook()
        book.take(stream(at: now), now: now)
        book.take(stream("x", at: now, by: other), now: now)
        XCTAssertEqual(book.onAir(web: [host], now: now).values.map(\.event.id), [stream(at: now).id])
    }

    func testTimeEndsASavedStream() {
        var book = WotLiveBook()
        book.take(stream(at: now, ends: now + 300), now: now)
        XCTAssertEqual(onAir(book), 1)
        XCTAssertEqual(onAir(book, at: now + 301), 0, "past its own end")
        var silent = WotLiveBook()
        silent.take(stream(at: now), now: now)
        XCTAssertEqual(onAir(silent, at: now + LiveChat.staleAfterSeconds + 1), 0, "an hour with no word")
        silent.beginRound(now: now + LiveChat.staleAfterSeconds + 61)
        XCTAssertTrue(silent.streams.isEmpty)
    }

    func testAStreamNoRelayHasAnyMoreGoesOnlyWhenAllAnswered() {
        var book = WotLiveBook()
        book.take(stream(at: now), now: now)
        book.beginRound(now: now + 90)
        book.endRound(everyRelayAnswered: false)
        XCTAssertEqual(onAir(book), 1, "the relay that failed may be the one that has it")
        book.beginRound(now: now + 180)
        XCTAssertNil(book.take(stream(at: now), now: now + 180), "the same event is no news")
        book.endRound(everyRelayAnswered: true)
        XCTAssertEqual(onAir(book), 1, "but it was heard")
        book.beginRound(now: now + 270)
        book.endRound(everyRelayAnswered: true)
        XCTAssertEqual(onAir(book), 0)
    }

    func testAnEventFromTheFutureIsNotTaken() {
        var book = WotLiveBook()
        XCTAssertNil(book.take(stream(at: now + 3_600), now: now))
        XCTAssertTrue(book.streams.isEmpty)
    }

    func testRoomsGoWhenEmptyOffTheListOrOld() {
        var book = WotLiveBook()
        book.setRoom("a", people: ["11111111"], now: now)
        book.setRoom("b", people: ["11111111", "22222222"], now: now)
        book.setRoom("c", people: ["33333333"], now: now)
        XCTAssertEqual(book.freshRooms(now: now).map(\.name), ["b", "a", "c"], "fullest first")
        book.setRoom("a", people: [], now: now)
        XCTAssertEqual(book.freshRooms(now: now).map(\.name), ["b", "c"])
        book.keepRooms(["b"])
        XCTAssertEqual(book.freshRooms(now: now).map(\.name), ["b"])
        XCTAssertTrue(book.freshRooms(now: now + WotLiveBook.roomFresh + 1).isEmpty)
    }

    func testDiskKeepsOnlyWhoIsLiveOnYourWeb() throws {
        var book = WotLiveBook()
        book.take(stream(at: now), now: now)
        book.take(stream("over", status: "ended", at: now), now: now)
        book.take(stream("x", at: now, by: other), now: now)
        book.setRoom("a", people: ["11111111"], now: now)
        let saved = try JSONEncoder().encode(book.toSave(web: [host], now: now))
        let back = try JSONDecoder().decode(WotLiveBook.self, from: saved)
        XCTAssertEqual(back.streams.values.map(\.event.id), [stream(at: now).id])
        XCTAssertEqual(back.freshRooms(now: now).map(\.name), ["a"])
    }

    func testAnEventWithABadSignatureIsNotTaken() {
        var forged = raw(at: now)
        forged["content"] = "changed"
        var book = WotLiveBook()
        XCTAssertNil(book.take(LiveAnnouncement(forged)!, now: now))
        XCTAssertTrue(book.streams.isEmpty)
        // Nor does a newer forgery push the real one out.
        XCTAssertNotNil(book.take(stream(at: now - 60), now: now))
        XCTAssertNil(book.take(LiveAnnouncement(forged)!, now: now))
        XCTAssertEqual(onAir(book), 1)
    }

    func testAStreamNamingAHostWithoutProofIsItsSigners() {
        let named = LiveAnnouncement(raw(at: now, by: other, [["p", host, "", "Host"]]))!
        var book = WotLiveBook()
        XCTAssertEqual(book.take(named, now: now)?.host, other.pubkey)
        XCTAssertEqual(onAir(book), 0)
    }

    /// The host and its proof are the same after a restart.
    func testAProvenHostIsStillLiveFromDisk() throws {
        var book = WotLiveBook()
        book.take(LiveAnnouncement(raw(at: now, by: other, [["p", host, "", "Host", me.proof(for: other, d: "s")]]))!, now: now)
        XCTAssertEqual(onAir(book), 1)
        let back = try JSONDecoder().decode(WotLiveBook.self, from: JSONEncoder().encode(book.toSave(web: [host], now: now)))
        XCTAssertEqual(back.streamEvents, book.streamEvents)
        XCTAssertEqual(onAir(back), 1)
    }

    /// What builds 151 to 155 saved: no content, no signature.
    func testAnOldFileLosesItsStreamsAndKeepsItsRooms() throws {
        let old = """
        {"streams":{"30311:\(host):s":{"id":"\(host)","pubkey":"\(host)","createdAt":\(now),"tags":[["d","s"],["status","live"]]}},
         "rooms":{"a":{"people":["11111111"],"seenAt":\(now)}}}
        """
        var book = try JSONDecoder().decode(WotLiveBook.self, from: Data(old.utf8))
        XCTAssertTrue(book.streams.isEmpty)
        XCTAssertEqual(book.freshRooms(now: now).map(\.name), ["a"])
        XCTAssertNotNil(book.take(stream(at: now), now: now), "back with the next answer")
    }

    func testAChangedSavedStreamDropsOutAlone() throws {
        var book = WotLiveBook()
        book.take(stream("good", at: now), now: now)
        book.take(stream("bad", at: now), now: now)
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(book)) as! [String: Any]
        var streams = saved["streams"] as! [String: [String: Any]]
        streams["30311:\(host):bad"]!["content"] = "changed"
        saved["streams"] = streams
        let back = try JSONDecoder().decode(WotLiveBook.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertEqual(back.streams.keys.sorted(), ["30311:\(host):good"])
    }
}
