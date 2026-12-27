import XCTest
@testable import MediaLogic

/// A relay is asked for older DMs until it has nothing more.
final class DMPageWalkTests: XCTestCase {
    /// A relay holding `times` (one message each), sending `cap` at most.
    private func walk(_ times: [Int64], cap: Int, readsUntil: Bool = true) -> (got: Set<String>, reqs: Int, ended: Bool) {
        let held = times.enumerated().map { (id: "m\($0.offset)", at: $0.element) }.sorted { $0.at > $1.at }
        var walk = DMPageWalk(), got = Set<String>(), until = Int64.max, reqs = 0
        while reqs < 500 {
            reqs += 1
            for m in held.filter({ !readsUntil || $0.at <= until }).prefix(cap) {
                got.insert(m.id)
                walk.arrived(m.id, at: m.at)
            }
            guard case .older(let next) = walk.ended() else { return (got, reqs, true) }
            until = next
        }
        return (got, reqs, false)
    }

    func testNothingThereIsOneREQ() {
        XCTAssertEqual(walk([], cap: 500).reqs, 1)
    }

    func testAShortInboxCostsAShortREQOrTwoMore() {
        let few = walk([5, 6, 7], cap: 500)
        XCTAssertEqual(few.got.count, 3)
        XCTAssertEqual(few.reqs, 3)
        XCTAssertEqual(walk((0..<100).map { Int64($0) }, cap: 500).reqs, 2)
    }

    func testEverythingPastTheCapArrives() {
        for cap in [1, 20, 499, 500] {
            let count = cap == 1 ? 40 : 2_200
            let r = walk((0..<count).map { Int64(1_000 + $0) }, cap: cap)
            XCTAssertEqual(r.got.count, count, "cap \(cap)")
            XCTAssertTrue(r.ended)
        }
    }

    /// The page ends in the middle of a second: its other messages come next.
    func testASecondCutInHalfIsReadWhole() {
        let r = walk((0..<300).map { Int64(1_000 + $0 / 3) }, cap: 100)
        XCTAssertEqual(r.got.count, 300)
    }

    /// More in one second than the relay sends at once: go past it, don't stop there.
    func testAFullSecondDoesNotHideWhatIsOlder() {
        let r = walk(Array(repeating: 1_000, count: 10) + [1, 2, 3], cap: 10)
        XCTAssertEqual(r.got.count, 13)
        XCTAssertTrue(r.ended)
    }

    func testARelayThatIgnoresUntilEnds() {
        let r = walk((0..<50).map { Int64(1_000 + $0) }, cap: 10, readsUntil: false)
        XCTAssertTrue(r.ended)
        XCTAssertLessThan(r.reqs, 5)
    }

    // MARK: - Messages that arrive during the read

    /// Every stored message is read with `live` arriving on `page` of the
    /// read, `before` that many of its stored ones.
    private func missed(live: [Int64], page: Int, before: Int, cap: Int = 500, stored: Int = 2_000) -> Int {
        var relay = (0..<stored).map { (id: "m\($0)", at: Int64(1_001 + $0)) }
        var walk = DMPageWalk(), got = Set<String>(), until = Int64.max, reqs = 0
        while reqs < 500 {
            reqs += 1
            let held = relay.filter { $0.at <= until }.sorted { $0.at > $1.at }.prefix(cap)
            var frames = Array(held)
            if reqs == page {
                let new = live.enumerated().map { (id: "live\($0.offset)", at: $0.element) }
                frames.insert(contentsOf: new.filter { $0.at <= until }, at: min(before, frames.count))
                relay += new
            }
            for m in frames { got.insert(m.id); walk.arrived(m.id, at: m.at) }
            guard case .older(let next) = walk.ended() else { break }
            until = next
        }
        return (0..<stored).filter { !got.contains("m\($0)") }.count
    }

    /// NIP-17 sets times back by up to two days: a new message can look older
    /// than all the relay has sent so far, wherever it comes in.
    func testAMessageArrivingDuringTheReadHidesNothing() {
        for cap in [20, 100, 500] {
            for page in 1...3 {
                for before in [0, 1, cap / 2, cap - 1, cap] {
                    for live: [Int64] in [[1_200], [999], [5_000], [1_300, 1_200], [1_200, 1_300], [5_000, 1_100, 1_050, 1_400]] {
                        XCTAssertEqual(missed(live: live, page: page, before: before, cap: cap), 0,
                                       "cap \(cap) page \(page) before \(before) live \(live)")
                    }
                }
            }
        }
    }

    func testManyArrivingAtOnceHideNothing() {
        let burst = (0..<100).map { Int64(1_150 - $0) }
        for before in [0, 250, 500] { XCTAssertEqual(missed(live: burst, page: 1, before: before), 0) }
        // Before the end any number: what the relay sends next is higher.
        XCTAssertEqual(missed(live: (0..<400).map { Int64(1_450 - $0) }, page: 1, before: 0), 0)
    }

    func testAShortInboxIsReadWholeToo() {
        for stored in 1...12 {
            for before in 0...stored {
                XCTAssertEqual(missed(live: [500], page: 1, before: before, cap: 5, stored: stored), 0, "\(stored) \(before)")
            }
        }
    }

    /// A relay that doesn't sort its answer.
    func testOldestFirstIsReadWhole() {
        var walk = DMPageWalk(), got = Set<Int64>(), until = Int64.max, reqs = 0
        while reqs < 100 {
            reqs += 1
            for t in (1...950).map({ Int64($0) }).filter({ $0 <= until }).suffix(200) { got.insert(t); walk.arrived("\(t)", at: t) }
            guard case .older(let next) = walk.ended() else { break }
            until = next
        }
        XCTAssertEqual(got.count, 950)
    }
}
