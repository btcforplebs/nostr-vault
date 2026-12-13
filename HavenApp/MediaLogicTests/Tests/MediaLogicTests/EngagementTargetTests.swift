import XCTest
@testable import MediaLogic

final class EngagementTargetTests: XCTestCase {
    let root = "464a86c1", reply = "1600406f"

    func testRootReactionIsNotCountedOnTheReply() {
        XCTAssertFalse(EngagementTarget.isFor(reply, kind: 7, tags: [["e", root], ["p", "c3f6"]]))
        XCTAssertTrue(EngagementTarget.isFor(root, kind: 7, tags: [["e", root], ["p", "c3f6"]]))
    }

    func testReactionCountsOnTheLastETagOnly() {
        // Old clients copy the note's own e tags first; the last is the target.
        let tags = [["e", root, "", "root"], ["e", reply, "", "reply"], ["e", "later"]]
        XCTAssertTrue(EngagementTarget.isFor("later", kind: 7, tags: tags))
        XCTAssertFalse(EngagementTarget.isFor(reply, kind: 7, tags: tags))
    }

    func testZapAndRepostUseTheirETag() {
        XCTAssertTrue(EngagementTarget.isFor(reply, kind: 9735, tags: [["p", "x"], ["e", reply]]))
        XCTAssertFalse(EngagementTarget.isFor(reply, kind: 9735, tags: [["e", root]]))
        XCTAssertTrue(EngagementTarget.isFor(reply, kind: 6, tags: [["e", reply, "wss://r"], ["p", "x"]]))
        XCTAssertFalse(EngagementTarget.isFor(reply, kind: 6, tags: []))
    }
}
