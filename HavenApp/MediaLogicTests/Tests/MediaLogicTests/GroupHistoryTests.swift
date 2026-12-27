import XCTest
@testable import MediaLogic

/// A group's relay sends its newest messages only; older ones come a page at a time.
final class GroupHistoryTests: XCTestCase {
    /// A relay and the app's side of it, with the calls GroupService+Older makes.
    private struct Rig {
        var relay: [Int64], held = Set<Int64>(), h = GroupHistory(), asks = 0
        let cap = 200
        init(_ relay: ClosedRange<Int64>) { self.relay = Array(relay) }

        func page(_ until: Int64 = .max) -> [Int64] { Array(relay.filter { $0 <= until }.sorted(by: >).prefix(cap)) }

        /// Connects; `cutAfter`: the line drops after that many messages.
        @discardableResult
        mutating func connect(cutAfter: Int? = nil, with extra: [Int64] = []) -> Bool {
            h.reconnected()
            for t in page().prefix(cutAfter ?? cap) + extra { h.liveArrived("m\(t)", at: t); held.insert(t) }
            return cutAfter == nil && h.liveEnded()
        }

        /// New ones on the open connection.
        mutating func live(_ times: [Int64]) {
            relay += times
            for t in times { h.liveArrived("m\(t)", at: t); held.insert(t) }
        }

        @discardableResult
        mutating func ask() -> GroupHistory.Next {
            asks += 1
            for t in page(h.ask("s", oldest: held.min()!)) { h.arrived("m\(t)", at: t); held.insert(t) }
            return h.ended()
        }

        mutating func fill() { while ask() == .askNow, asks < 60 {} }
        mutating func toTheTop() { while ask() != .nothingOlder, asks < 60 {} }
        /// What the app doesn't have from `from` on.
        func missing(from: Int64 = 0) -> Int { Set(relay).filter { $0 >= from && !held.contains($0) }.count }
    }

    func testWalksBackToTheFirstMessage() {
        var r = Rig(1...950)
        XCTAssertFalse(r.connect())
        r.toTheTop()
        XCTAssertEqual(r.missing(), 0)
        XCTAssertLessThan(r.asks, 10)
        XCTAssertNil(r.h.asking)
    }

    func testNoAnswerIsNotTheEndAndTheSamePageIsAskedAgain() {
        var h = GroupHistory()
        XCTAssertEqual(h.ask("s1", oldest: 500), 500)
        h.gaveUp()
        XCTAssertNil(h.asking)
        XCTAssertEqual(h.ask("s2", oldest: 500), 500)
    }

    /// Each time the relay sends messages of the page but no EOSE.
    func testTimeoutsOnAPageDoNotEndTheHistory() {
        for part in [1, 150, 200] {
            for timeouts in 1...6 {
                var r = Rig(1...3_000)
                r.connect()
                r.ask()
                for _ in 0..<timeouts {
                    for t in r.page(r.h.ask("s", oldest: 1)).prefix(part) { r.h.arrived("m\(t)", at: t); r.held.insert(t) }
                    r.h.gaveUp()
                }
                r.toTheTop()
                XCTAssertEqual(r.missing(), 0, "\(part) \(timeouts)")
            }
        }
    }

    func testMoreMissedThanOneAnswerHoldsAreFetchedDownToWhatWeHave() {
        var r = Rig(1...400)
        r.connect()
        r.relay += 401...1_400
        XCTAssertTrue(r.connect())
        r.fill()
        XCTAssertEqual(r.missing(from: 201), 0)
        XCTAssertGreaterThan(r.missing(), 0, "what is older waits for the reader")
        r.toTheTop()
        XCTAssertEqual(r.missing(), 0)
    }

    /// The line drops at any point of the fill, and more are missed.
    func testASecondGapDuringTheFillLeavesNothingOut() {
        for pagesFirst in 0...4 {
            var r = Rig(1...300)
            r.connect()
            r.relay += 301...1_300
            XCTAssertTrue(r.connect())
            for _ in 0..<pagesFirst { r.ask() }
            _ = r.h.ask("lost", oldest: 1)
            r.relay += 1_301...1_700
            r.h.reconnected()
            XCTAssertTrue(r.h.askingIsLost)
            r.h.gaveUp()
            XCTAssertTrue(r.connect())
            r.fill()
            XCTAssertEqual(r.missing(from: 101), 0, "\(pagesFirst)")
            r.toTheTop()
            XCTAssertEqual(r.missing(), 0)
        }
    }

    /// A page that was on its way while a new gap opened counts for its own stretch.
    func testAPageEndingAfterANewGapOpened() {
        var r = Rig(1...900)
        r.connect()
        let until = r.h.ask("older", oldest: 1)
        r.relay += 901...1_500
        XCTAssertTrue(r.connect())
        for t in r.page(until) { r.h.arrived("m\(t)", at: t); r.held.insert(t) }
        XCTAssertEqual(r.h.ended(), .askNow)
        r.fill()
        r.toTheTop()
        XCTAssertEqual(r.missing(), 0)
    }

    /// The answer was cut short: its messages are here, the ones under it aren't.
    func testAnAnswerCutShortIsNotTheEndOfTheGap() {
        for cut in [1, 100, 200] {
            var r = Rig(1...300)
            r.connect()
            r.relay += 301...1_300
            r.connect(cutAfter: cut)
            XCTAssertTrue(r.connect(), "\(cut)")
            r.fill()
            XCTAssertEqual(r.missing(from: 101), 0)
        }
    }

    /// Written without a connection, sent later: it sits in the middle of the gap.
    func testAnOwnMessageInTheGapIsNotItsEnd() {
        var r = Rig(1...300)
        r.connect()
        r.held.insert(900)
        r.relay += 301...1_300
        XCTAssertTrue(r.connect())
        r.fill()
        XCTAssertEqual(r.missing(from: 101), 0)
        // The same with it arriving during the relay's answer.
        r.relay += 1_301...2_300
        XCTAssertTrue(r.connect(with: [1_400]))
        r.fill()
        XCTAssertEqual(r.missing(from: 101), 0)
    }

    /// A message with an old time, before the reader scrolls up.
    func testAnOldTimeDoesNotMoveWhereOlderPagesStart() {
        var r = Rig(1...950)
        r.connect()
        r.live([951, 200, 952])
        r.toTheTop()
        XCTAssertEqual(r.missing(), 0)
    }

    func testWhatCameLiveIsNotMissing() {
        var r = Rig(1...300)
        r.connect()
        r.live(Array(301...700))
        r.relay += 701...720
        XCTAssertFalse(r.connect())
        XCTAssertFalse(r.connect())
        XCTAssertEqual(r.missing(from: 101), 0)
    }

    /// A clock that runs ahead must not hide what is missed after it.
    func testAMessageFromTheFutureDoesNotHideAGap() {
        var h = GroupHistory()
        h.liveArrived("a", at: 100, now: 100)
        h.liveArrived("ahead", at: 9_000, now: 100)
        XCTAssertFalse(h.liveEnded())
        h.reconnected()
        for t in 400...600 { h.liveArrived("m\(t)", at: Int64(t), now: 700) }
        XCTAssertTrue(h.liveEnded())
    }

    func testAnEmptyGroupHasNoGap() {
        var h = GroupHistory()
        XCTAssertFalse(h.liveEnded())
        h.reconnected()
        XCTAssertFalse(h.liveEnded())
    }

    func testFilters() {
        let ref = GroupRef(relayURL: "wss://r.example", groupId: "g")
        XCTAssertEqual(GroupFrames.contentFilter(ref, until: 77)["until"] as? Int, 77)
        XCTAssertNil(GroupFrames.contentFilter(ref)["until"])
        XCTAssertEqual(GroupFrames.reactionsFilter(ref, on: ["a"])["#e"] as? [String], ["a"])
    }
}
