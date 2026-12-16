import XCTest
@testable import MediaLogic

final class ProfileReachTests: XCTestCase {
    private let indexers = ["wss://purplepag.es", "wss://relay.primal.net"]

    func testCountsAcceptedAndNamesIndexers() {
        var reach = ProfileReach()
        reach.begin(relays: ["wss://a.example", "wss://purplepag.es", "wss://relay.primal.net"])
        XCTAssertFalse(reach.record(relay: "wss://a.example", success: true, message: ""))
        XCTAssertFalse(reach.record(relay: "wss://purplepag.es/", success: false, message: "duplicate: have it"))
        XCTAssertTrue(reach.record(relay: "wss://relay.primal.net", success: true, message: ""))
        let s = reach.summary(indexers: indexers)
        XCTAssertEqual(s.accepted.count, 3)
        XCTAssertEqual(s.indexersReached, ["purplepag.es", "Primal"])
        let m = ProfileReach.message(s)
        XCTAssertEqual(m?.text, "Sent to 3 relays, including purplepag.es and Primal")
        XCTAssertEqual(m?.warning, false)
    }

    func testOneAcceptedWarns() {
        var reach = ProfileReach()
        reach.begin(relays: ["wss://a.example", "wss://relay.primal.net"])
        reach.record(relay: "wss://a.example", success: false, message: "blocked")
        reach.record(relay: "wss://relay.primal.net", success: true, message: "")
        let m = ProfileReach.message(reach.summary(indexers: indexers))
        XCTAssertEqual(m?.warning, true)
        XCTAssertTrue(m?.text.hasPrefix("Sent to 1 relay, including Primal. Only one relay") == true, m?.text ?? "nil")
    }

    func testTwoAcceptedDoesNotWarn() {
        var reach = ProfileReach()
        reach.begin(relays: ["wss://a.example", "wss://b.example", "wss://c.example"])
        reach.record(relay: "wss://a.example", success: true, message: "")
        reach.record(relay: "wss://b.example", success: true, message: "")
        let m = ProfileReach.message(reach.summary(indexers: indexers))
        XCTAssertEqual(m?.text, "Sent to 2 relays")
        XCTAssertEqual(m?.warning, false)
        XCTAssertFalse(reach.isComplete)
    }

    func testNoneAcceptedLeavesItToTheRefusedPath() {
        var reach = ProfileReach()
        reach.begin(relays: ["wss://a.example"])
        XCTAssertTrue(reach.record(relay: "wss://a.example", success: false, message: "timeout"))
        XCTAssertNil(ProfileReach.message(reach.summary(indexers: indexers)))
    }

    func testOnlyFirstAnswerPerRelayAndUnknownRelaysCount() {
        var reach = ProfileReach()
        reach.begin(relays: ["wss://a.example", "wss://a.example/"])
        XCTAssertEqual(reach.relays.count, 1)
        reach.record(relay: "wss://a.example", success: false, message: "timeout")
        reach.record(relay: "wss://a.example", success: true, message: "")
        reach.record(relay: "wss://other.example", success: true, message: "")
        XCTAssertEqual(reach.summary(indexers: indexers).accepted, [])
    }

    func testNothingCountsBeforeBegin() {
        var reach = ProfileReach()
        XCTAssertFalse(reach.record(relay: "wss://a.example", success: true, message: ""))
        reach.begin(relays: ["wss://a.example"])
        XCTAssertFalse(reach.isComplete)
    }
}

final class ZapAddressTests: XCTestCase {
    func testBothSetGivesLud16() {
        // Binsky's shape: a profile carrying both a lud16 and a lud06.
        XCTAssertEqual(ZapAddress.of(lud16: "a@b.com", lud06: "lnurl1x"), "a@b.com")
    }

    func testLud06OnlyGivesTheLnurl() {
        XCTAssertEqual(ZapAddress.of(lud16: nil, lud06: "lnurl1x"), "lnurl:lnurl1x")
        XCTAssertEqual(ZapAddress.of(lud16: "", lud06: "lnurl1x"), "lnurl:lnurl1x")
    }

    func testLud16OnlyGivesLud16() {
        XCTAssertEqual(ZapAddress.of(lud16: "a@b.com", lud06: nil), "a@b.com")
        XCTAssertEqual(ZapAddress.of(lud16: "a@b.com", lud06: ""), "a@b.com")
        XCTAssertNil(ZapAddress.of(lud16: nil, lud06: nil))
        XCTAssertNil(ZapAddress.of(lud16: "", lud06: ""))
    }

    func testFreshReplacesTheCachedAddress() {
        XCTAssertEqual(ZapAddress.pick(passed: "old@x.com", cachedBefore: "old@x.com", fresh: "new@y.com"), "new@y.com")
    }

    func testAnAddressNotFromTheProfileIsKept() {
        XCTAssertEqual(ZapAddress.pick(passed: "split@x.com", cachedBefore: "old@x.com", fresh: "new@y.com"), "split@x.com")
    }

    func testNoFreshKeepsPassed() {
        XCTAssertEqual(ZapAddress.pick(passed: "old@x.com", cachedBefore: "old@x.com", fresh: nil), "old@x.com")
        XCTAssertEqual(ZapAddress.pick(passed: "old@x.com", cachedBefore: "old@x.com", fresh: ""), "old@x.com")
    }
}

final class ProfileOutboxBatchTests: XCTestCase {
    func testAddsWriteRelaysForPeopleWithAKnownList() {
        let plan = ProfileOutboxBatch.plan(
            pubkeys: ["a", "b", "c"],
            outbox: ["a": ["wss://own.example", "wss://shared.example", "wss://third.example"],
                     "b": ["wss://shared.example"]],
            alreadyAsked: ["wss://purplepag.es"])
        XCTAssertEqual(plan.map(\.relay), ["wss://shared.example", "wss://own.example"])
        XCTAssertEqual(plan.first?.pubkeys, ["a", "b"])
        XCTAssertFalse(plan.contains { $0.relay == "wss://third.example" }, "only the first two write relays per person")
    }

    func testPersonAlreadyCoveredIsLeftOut() {
        let plan = ProfileOutboxBatch.plan(pubkeys: ["a"], outbox: ["a": ["wss://x.example", "wss://purplepag.es/"]],
                                           alreadyAsked: ["wss://purplepag.es"])
        XCTAssertTrue(plan.isEmpty)
    }

    func testLocalAndPlainRelaysAreSkipped() {
        let plan = ProfileOutboxBatch.plan(pubkeys: ["a"],
                                           outbox: ["a": ["ws://127.0.0.1:4869", "wss://192.168.1.5", "ws://plain.example", "wss://ok.example"]],
                                           alreadyAsked: [])
        XCTAssertEqual(plan.map(\.relay), ["wss://ok.example"])
    }

    func testCappedAtMaxRelays() {
        var outbox: [String: [String]] = [:]
        for i in 0..<20 { outbox["p\(i)"] = ["wss://r\(i).example"] }
        let plan = ProfileOutboxBatch.plan(pubkeys: (0..<20).map { "p\($0)" }, outbox: outbox, alreadyAsked: [])
        XCTAssertEqual(plan.count, ProfileOutboxBatch.maxRelays)
        XCTAssertEqual(plan.first?.relay, "wss://r0.example")
    }
}

final class PersonRelayRowsTests: XCTestCase {
    func testWriteFirstAndBothMerged() {
        let rows = PersonRelayRows.rows(write: ["wss://w.example", "wss://both.example/"],
                                        read: ["wss://both.example", "wss://r.example"])
        XCTAssertEqual(rows.map(\.shown), ["w.example", "both.example", "r.example"])
        XCTAssertEqual(rows.map(\.read), [false, true, true])
        XCTAssertEqual(rows.map(\.write), [true, true, false])
    }

    func testEmpty() {
        XCTAssertTrue(PersonRelayRows.rows(write: [], read: []).isEmpty)
    }
}
