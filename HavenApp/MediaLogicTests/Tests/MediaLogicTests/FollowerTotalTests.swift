import XCTest
@testable import MediaLogic

final class FollowerTotalTests: XCTestCase {
    func testVertexIsWhole() {
        XCTAssertEqual(FollowerTotal.pick(vertex: 1250, relayCount: 681, streamed: 100, inside: 494),
                       FollowerTotal(count: 1250, partial: false))
    }

    func testRelaysAloneAreALowerBound() {
        XCTAssertEqual(FollowerTotal.pick(vertex: nil, relayCount: 681, streamed: 900, inside: 494),
                       FollowerTotal(count: 900, partial: true))
    }

    func testNeverBelowInWeb() {
        XCTAssertEqual(FollowerTotal.pick(vertex: 300, relayCount: nil, streamed: nil, inside: 494),
                       FollowerTotal(count: 494, partial: false))
    }

    func testUnknownIsHidden() {
        XCTAssertNil(FollowerTotal.pick(vertex: nil, relayCount: nil, streamed: nil, inside: 12))
        XCTAssertNil(FollowerTotal.pick(vertex: nil, relayCount: 0, streamed: nil, inside: 0))
    }
}
