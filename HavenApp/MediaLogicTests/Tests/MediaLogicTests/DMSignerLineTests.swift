import XCTest
@testable import MediaLogic

/// The order messages go to the signer in, and one it never answers about.
final class DMSignerLineTests: XCTestCase {
    private func order(_ line: DMSignerLine, _ list: [(id: String, at: Int64)]) -> [String] {
        list.sorted { line.goesBefore(($0.id, $0.at, false), ($1.id, $1.at, false)) }.map(\.id)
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

    // MARK: - Large ones, which may never get through to the signer

    func testLargeIsWellUnderWhatASignersRelayTakes() {
        XCTAssertFalse(DMSignerLine.isLarge(String(repeating: "a", count: 16_000)))
        XCTAssertTrue(DMSignerLine.isLarge(String(repeating: "a", count: 43_780)))
    }

    func testALargeOneWithoutAnAnswerDoesNotParkTheOthers() {
        var line = DMSignerLine()
        line.noAnswer("big", large: true)
        XCTAssertTrue(line.mayAsk("small"))
        XCTAssertTrue(line.goesBefore(("small", 1, false), ("big", 9, true)))
        line.noAnswer("small")
        XCTAssertFalse(line.mayAsk("other"), "a small one does")
    }

    func testLargeOnesGoAfterTheOthersFromTheStart() {
        let line = DMSignerLine()
        XCTAssertTrue(line.goesBefore(("small", 1, false), ("big", 9, true)))
        XCTAssertTrue(line.goesBefore(("big2", 9, true), ("big1", 8, true)))
    }

    func testALargeProbeLeavesTheLineParked() {
        var line = DMSignerLine()
        line.noAnswer("small")
        line.startRound(userAsked: false)
        line.probe("big")
        line.noAnswer("big", large: true)
        XCTAssertFalse(line.mayAsk("small"))
        XCTAssertTrue(line.goesBefore(("small", 1, false), ("big", 9, true)))
    }

    /// Asking about each again would hold up a new message for one timeout each.
    func testOneLargeOneIsAskedAboutAgainPerRound() {
        var line = DMSignerLine()
        line.noAnswer("a", large: true)
        line.noAnswer("b", large: true)
        line.startRound(userAsked: false)
        XCTAssertTrue(line.mayAsk("a", large: true))
        line.noAnswer("a", large: true)
        XCTAssertFalse(line.mayAsk("b", large: true))
        XCTAssertTrue(line.mayAsk("new", large: true))
        XCTAssertTrue(line.mayAsk("small"))
        line.startRound(userAsked: true)
        line.noAnswer("a", large: true)
        XCTAssertTrue(line.mayAsk("b", large: true), "Retry asks about them all")
    }
}
