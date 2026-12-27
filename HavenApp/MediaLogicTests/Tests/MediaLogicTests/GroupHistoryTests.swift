import XCTest
@testable import MediaLogic

/// A group's relay sends its newest messages only; older ones come a page at a time.
final class GroupHistoryTests: XCTestCase {
    /// A relay with messages at the seconds `times`, `cap` at most per answer.
    private func page(_ times: [Int64], until: Int64, cap: Int) -> [Int64] {
        Array(times.filter { $0 <= until }.sorted(by: >).prefix(cap))
    }

    func testWalksBackToTheFirstMessage() {
        let times = (1...950).map { Int64($0) }
        var held = Set(page(times, until: .max, cap: 200)), h = GroupHistory(), asks = 0
        while asks < 20 {
            asks += 1
            let until = h.ask("s", oldest: held.min()!)
            for t in page(times, until: until, cap: 200) { h.arrived("m\(t)", at: t, isKnown: held.contains(t)); held.insert(t) }
            if h.ended() == .nothingOlder { break }
        }
        XCTAssertEqual(held.count, 950)
        XCTAssertLessThan(asks, 10)
        XCTAssertNil(h.asking)
    }

    func testNoAnswerIsNotTheEndAndTheSamePageIsAskedAgain() {
        var h = GroupHistory()
        XCTAssertEqual(h.ask("s1", oldest: 500), 500)
        h.gaveUp()
        XCTAssertNil(h.asking)
        XCTAssertEqual(h.ask("s2", oldest: 500), 500)
    }

    func testMoreMissedThanOneAnswerHoldsAreFetchedUpToWhatWeHave() {
        let times = (1...1000).map { Int64($0) }
        var held = Set(times.filter { (201...400).contains($0) }), h = GroupHistory()
        h.reconnected()
        for t in page(times, until: .max, cap: 200) { h.liveArrived(at: t, isKnown: held.contains(t)); held.insert(t) }
        XCTAssertTrue(h.liveEnded(hadMessages: true))
        var next = GroupHistory.Next.askNow, asks = 0
        while next == .askNow, asks < 20 {
            asks += 1
            let until = h.ask("g", oldest: held.min()!)
            for t in page(times, until: until, cap: 200) { h.arrived("m\(t)", at: t, isKnown: held.contains(t)); held.insert(t) }
            next = h.ended()
        }
        XCTAssertEqual(next, .mayHaveOlder)
        XCTAssertTrue(held.isSuperset(of: Set(201...1000)))
        XCTAssertEqual(h.ask("o", oldest: 201), 201, "then on from the oldest")
    }

    func testNoGapWhenTheAnswerReachesWhatWeHaveOrIsTheFirst() {
        var h = GroupHistory()
        h.liveArrived(at: 10, isKnown: false)
        XCTAssertFalse(h.liveEnded(hadMessages: false))
        h.liveArrived(at: 12, isKnown: false); h.liveArrived(at: 10, isKnown: true)
        XCTAssertFalse(h.liveEnded(hadMessages: true))
        XCTAssertFalse(h.liveEnded(hadMessages: true), "nothing came")
    }

    func testThePageStartingAtASecondWeHaveDoesNotCloseTheGap() {
        var h = GroupHistory()
        h.liveArrived(at: 900, isKnown: false)
        XCTAssertTrue(h.liveEnded(hadMessages: true))
        _ = h.ask("g", oldest: 1)
        h.arrived("m900", at: 900, isKnown: true)
        h.arrived("m850", at: 850, isKnown: false)
        XCTAssertEqual(h.ended(), .askNow)
    }

    func testFilters() {
        let ref = GroupRef(relayURL: "wss://r.example", groupId: "g")
        XCTAssertEqual(GroupFrames.contentFilter(ref, until: 77)["until"] as? Int, 77)
        XCTAssertNil(GroupFrames.contentFilter(ref)["until"])
        XCTAssertEqual(GroupFrames.reactionsFilter(ref, on: ["a"])["#e"] as? [String], ["a"])
    }
}
