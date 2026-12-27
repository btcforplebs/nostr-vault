import XCTest
@testable import MediaLogic

/// The order messages go to the signer in, and one it never answers about.
final class DMSignerLineTests: XCTestCase {
    private func order(_ line: DMSignerLine, _ list: [(id: String, at: Int64)]) -> [String] {
        list.sorted { line.goesBefore($0, $1) }.map(\.id)
    }

    func testNewestFirst() {
        XCTAssertEqual(order(DMSignerLine(), [("old", 1), ("new", 3), ("mid", 2)]), ["new", "mid", "old"])
    }

    /// The newest one is the one it never answers: the others must not wait behind it.
    func testOneWithoutAnAnswerGoesLast() {
        var line = DMSignerLine()
        line.noAnswer("new")
        XCTAssertFalse(line.mayAsk("old"))
        XCTAssertEqual(order(line, [("old", 1), ("new", 3), ("mid", 2)]), ["mid", "old", "new"])
        line.probe("mid")
        XCTAssertTrue(line.answered("mid"))
        XCTAssertTrue(line.mayAsk("old"))
    }

    func testAnAnswerPutsItBackInOrder() {
        var line = DMSignerLine()
        line.noAnswer("new")
        line.probe("new")
        XCTAssertTrue(line.answered("new"))
        XCTAssertEqual(order(line, [("old", 1), ("new", 3)]), ["new", "old"])
    }
}
