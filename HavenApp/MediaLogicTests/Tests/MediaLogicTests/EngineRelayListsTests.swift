import XCTest
@testable import MediaLogic

/// Lane A-L: the engine directory's relay-list answer, and when
/// `relayListsFor` may tell a DM send "filed, don't wait" (Tron #3527 #2).
final class EngineRelayListsTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    // MARK: parse

    func testParseKeepsNilApartFromEmpty() throws {
        let text = #"{"\#(a)":{"write":["wss://w"],"read":[],"dm":null},"\#(b)":{}}"#
        let lists = try XCTUnwrap(EngineRelayLists.parse(text))
        XCTAssertEqual(lists[a], EngineRelayLists(write: ["wss://w"], read: [], dm: nil))
        XCTAssertEqual(lists[b], EngineRelayLists(write: nil, read: nil, dm: nil))
    }

    /// Lane A-X2: the 10002's and 10050's created_at, so an own account's
    /// list can go through applyRelayList; missing means none held (0).
    func testParseReadsTheListsDates() throws {
        let text = #"{"\#(a)":{"write":["wss://w"],"created_at":1797000000,"dm_created_at":1796000000},"\#(b)":{"read":["wss://r"]}}"#
        let lists = try XCTUnwrap(EngineRelayLists.parse(text))
        XCTAssertEqual(lists[a]?.createdAt, 1_797_000_000)
        XCTAssertEqual(lists[a]?.dmCreatedAt, 1_796_000_000)
        XCTAssertEqual(lists[b]?.createdAt, 0)
        XCTAssertEqual(lists[b]?.dmCreatedAt, 0)
    }

    func testParseErrorAnswerIsNil() {
        XCTAssertNil(EngineRelayLists.parse(#"{"error":"engine not running"}"#))
        XCTAssertNil(EngineRelayLists.parse("not json"))
    }

    func testParseSkipsNonObjectEntries() throws {
        let lists = try XCTUnwrap(EngineRelayLists.parse(#"{"\#(a)":"x","\#(b)":{"dm":["wss://d"]}}"#))
        XCTAssertNil(lists[a])
        XCTAssertEqual(lists[b]?.dm, ["wss://d"])
    }

    // MARK: done

    func testEngineFiledEverythingIsTrue() {
        XCTAssertTrue(RelayListsSettled.done(ownPending: 0, missing: 2, asked: 2, engineFiled: true))
    }

    func testNothingMissingIsTrue() {
        XCTAssertTrue(RelayListsSettled.done(ownPending: 0, missing: 0, asked: 0, engineFiled: false))
    }

    /// The bug: an own account's list went to the socket lookup, nothing was
    /// asked of the engine, and done said true, so a DM to it left before
    /// its 10050 came.
    func testOwnAccountStillLookingIsFalse() {
        XCTAssertFalse(RelayListsSettled.done(ownPending: 1, missing: 0, asked: 0, engineFiled: false))
        XCTAssertFalse(RelayListsSettled.done(ownPending: 1, missing: 1, asked: 1, engineFiled: true))
    }

    /// One person was already in flight on another screen's lookup: the
    /// engine filing the others doesn't make that one's list arrive.
    func testSomeoneInFlightElsewhereIsFalse() {
        XCTAssertFalse(RelayListsSettled.done(ownPending: 0, missing: 2, asked: 1, engineFiled: true))
        XCTAssertFalse(RelayListsSettled.done(ownPending: 0, missing: 1, asked: 0, engineFiled: false))
    }

    func testEngineFailedIsFalse() {
        XCTAssertFalse(RelayListsSettled.done(ownPending: 0, missing: 1, asked: 1, engineFiled: false))
    }

    // MARK: the DM wait's cap

    func testRemainingNeverNegative() {
        let now = Date()
        XCTAssertEqual(DMRelayWait.remaining(until: now.addingTimeInterval(1.5), now: now), 1.5, accuracy: 0.001)
        XCTAssertEqual(DMRelayWait.remaining(until: now.addingTimeInterval(-3), now: now), 0)
        XCTAssertEqual(DMRelayWait.cap, 4)
    }
}
