import XCTest
@testable import MediaLogic

/// NV_FIRST_RUN_APPLE_2026_12_03 causes 1 and 2: follows 3 and 4 were
/// refused when both relays didn't answer in 6 s, or rolled back when our
/// own sockets timed out, so a new account never reached 5.
final class FollowSendRetryTests: XCTestCase {
    private func lookup(_ event: Int64?, answered: Int = 1, ahead: Bool = false) -> ReplaceableLookup<Int64> {
        var l = ReplaceableLookup(event: event, asked: 3, answered: answered,
                                  answeredBy: answered > 0 ? ["wss://a.example"] : [], from: [])
        l.ahead = ahead
        return l
    }

    func testDelayGrowsThenHoldsAtThirtySeconds() {
        XCTAssertEqual(FollowSendRetry.delay(attempt: 1), 3)
        XCTAssertEqual(FollowSendRetry.delay(attempt: 2), 6)
        XCTAssertEqual(FollowSendRetry.delay(attempt: 4), 24)
        XCTAssertEqual(FollowSendRetry.delay(attempt: 5), 30)
        XCTAssertEqual(FollowSendRetry.delay(attempt: 500), 30)
        XCTAssertEqual(FollowSendRetry.delay(attempt: 0), 3)
    }

    func testSlowRelaysWaitInsteadOfRefusing() {
        guard case .wait = FollowSendRetry.step(ListMerge.EditBase<Int64>.unknown, required: false) else {
            return XCTFail("unknown must wait, not refuse")
        }
        guard case .wait = FollowSendRetry.step(ListMerge.EditBase<Int64>.unknown, required: true) else {
            return XCTFail("unknown must wait")
        }
    }

    func testNoRelayListWaitsOnlyForANewToNostrKey() {
        guard case .wait = FollowSendRetry.step(ListMerge.EditBase<Int64>.noRelayList, required: true) else {
            return XCTFail("a new key's 10002 is still going out")
        }
        guard case .noRelayList = FollowSendRetry.step(ListMerge.EditBase<Int64>.noRelayList, required: false) else {
            return XCTFail("other accounts are told")
        }
    }

    func testKnownBasesSign() {
        guard case .sign(.list(7)) = FollowSendRetry.step(ListMerge.EditBase<Int64>.list(7), required: false) else {
            return XCTFail()
        }
        guard case .sign(.none) = FollowSendRetry.step(ListMerge.EditBase<Int64>.none, required: true) else {
            return XCTFail()
        }
    }

    func testGuideAccountBuildsOnTheListItSignedHere() {
        let now: Int64 = 10_000
        let base = FollowSendRetry.guideBase(.unknown, required: true, lookup: lookup(nil), held: 9_000, now: now, createdAt: { $0 })
        guard case .list(9_000) = base else { return XCTFail("held list is the base, got \(base)") }
    }

    func testGuideAccountTakesTheNewerOfHeldAndARelayCopy() {
        let now: Int64 = 10_000
        let base = FollowSendRetry.guideBase(.unknown, required: true, lookup: lookup(9_500), held: 9_000, now: now, createdAt: { $0 })
        guard case .list(9_500) = base else { return XCTFail("got \(base)") }
    }

    func testGuideAccountWithNothingSeenStaysUnknown() {
        let base = FollowSendRetry.guideBase(.unknown, required: true, lookup: lookup(nil, answered: 0), held: nil, now: 10_000, createdAt: { $0 })
        guard case .unknown = base else { return XCTFail("nothing to build on, got \(base)") }
    }

    func testCopyFarAheadKeepsItUnknown() {
        let now: Int64 = 10_000
        let ahead = FollowSendRetry.guideBase(.unknown, required: true, lookup: lookup(now + ListMerge.maxSkew), held: 9_000, now: now, createdAt: { $0 })
        guard case .unknown = ahead else { return XCTFail("got \(ahead)") }
        let flagged = FollowSendRetry.guideBase(.unknown, required: true, lookup: lookup(nil, ahead: true), held: 9_000, now: now, createdAt: { $0 })
        guard case .unknown = flagged else { return XCTFail("got \(flagged)") }
    }

    func testOtherAccountsKeepTheMajorityRule() {
        let base = FollowSendRetry.guideBase(.unknown, required: false, lookup: lookup(9_500), held: 9_000, now: 10_000, createdAt: { $0 })
        guard case .unknown = base else { return XCTFail("only New to Nostr keys under 5 skip it, got \(base)") }
    }

    func testResendsOnlyTheNewestSignedList() {
        XCTAssertTrue(FollowSendRetry.resends(eventId: "a", newestSigned: "a"))
        XCTAssertFalse(FollowSendRetry.resends(eventId: "a", newestSigned: "b"))
        XCTAssertFalse(FollowSendRetry.resends(eventId: "a", newestSigned: nil))
    }

    /// The follow tap runs these rules and never refuses or rolls back for
    /// slow relays or unconfirmed broadcasts.
    func testTheFollowTapWaitsAndResends() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp/Services/Feed/FeedService+Follow.swift")
        let src = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(src.contains("FollowSendRetry.step("))
        XCTAssertTrue(src.contains("FollowSendRetry.guideBase("))
        XCTAssertTrue(src.contains("Self.sendContactList(event, owner: owner, attempt: 0)"))
        XCTAssertFalse(src.contains("fail(.refused"), "an unconfirmed broadcast is re-sent, not rolled back")
        XCTAssertFalse(src.contains("fail(.didNotAnswer"), "slow relays wait, not refuse")
    }

    /// A list no relay takes: today's pace for 10 minutes, then every 15 (Tod 2026-12-23).
    func testAListNoRelayTakesIsSentLessOftenAfterTenMinutes() {
        func wait(_ attempt: Int, _ running: TimeInterval, checked: Bool = true, required: Bool = false) -> TimeInterval {
            FollowSendRetry.resendDelay(attempt: attempt, running: running, checked: checked, required: required)
        }
        XCTAssertEqual([1, 2, 3, 4, 5, 20].map { wait($0, 599) }, [3, 6, 12, 24, 30, 30])
        XCTAssertEqual(wait(20, 600), 900)
        XCTAssertEqual(wait(20, 6000, checked: false), 30, "too few relays answered: goes out soon after it is back online")
        XCTAssertEqual(wait(20, 6000, required: true), 30, "still in the follow 5 guide")
    }
}
