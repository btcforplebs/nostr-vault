import XCTest
@testable import MediaLogic

final class FollowerTotalTests: XCTestCase {
    func testVertexIsWhole() {
        let total = FollowerTotal.pick(vertex: 1250, relayCount: 681, ledger: 494, streamed: 100, listed: 100)
        XCTAssertEqual(total, FollowerTotal(count: 1250, partial: false))
        XCTAssertEqual(total?.text, "1.2k")
    }

    func testWithoutVertexLargestKnownIsALowerBound() {
        let total = FollowerTotal.pick(vertex: nil, relayCount: 681, ledger: 494, streamed: 300, listed: 300)
        XCTAssertEqual(total, FollowerTotal(count: 681, partial: true))
        XCTAssertEqual(total?.text, "681+")
    }

    func testNeverBelowTheListedRows() {
        XCTAssertEqual(FollowerTotal.pick(vertex: 300, relayCount: nil, ledger: nil, streamed: nil, listed: 494),
                       FollowerTotal(count: 494, partial: false))
    }

    func testUnknownIsNil() {
        XCTAssertNil(FollowerTotal.pick(vertex: nil, relayCount: nil, ledger: nil, streamed: nil, listed: 0))
        XCTAssertNil(FollowerTotal.pick(vertex: nil, relayCount: 0, ledger: nil, streamed: nil, listed: 0))
    }

    func testShowingLineOnlyWhenListIsShort() {
        let total = FollowerTotal(count: 1300, partial: false)
        XCTAssertEqual(FollowerTotal.showingLine(listed: 100, total: total), "Showing 100 of 1.3k")
        XCTAssertNil(FollowerTotal.showingLine(listed: 1300, total: total))
        XCTAssertNil(FollowerTotal.showingLine(listed: 0, total: nil))
    }

    func testFollowingPrefersVertexAndHasNoPlus() {
        XCTAssertEqual(FollowerTotal.following(vertex: 1482, listed: 1400), FollowerTotal(count: 1482, partial: false))
        XCTAssertEqual(FollowerTotal.following(vertex: nil, listed: 210)?.text, "210")
        XCTAssertEqual(FollowerTotal.following(vertex: 90, listed: 120), FollowerTotal(count: 120, partial: false))
        XCTAssertNil(FollowerTotal.following(vertex: nil, listed: nil))
    }
}
