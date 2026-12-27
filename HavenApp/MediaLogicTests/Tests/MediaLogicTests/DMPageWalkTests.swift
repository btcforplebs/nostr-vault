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

    func testAFewMessagesCostOneShortREQMore() {
        let r = walk([5, 6, 7], cap: 500)
        XCTAssertEqual(r.got.count, 3)
        XCTAssertEqual(r.reqs, 2)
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
}
