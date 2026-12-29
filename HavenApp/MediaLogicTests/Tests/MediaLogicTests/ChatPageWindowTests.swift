import XCTest
@testable import MediaLogic

/// A chat draws its newest page, and one more each time the reader reaches the top.
final class ChatPageWindowTests: XCTestCase {
    private struct Item: Identifiable { let id: String }
    private func items(_ r: Range<Int>) -> [Item] { r.map { Item(id: "m\($0)") } }

    func testOpensWithTheNewestPage() {
        XCTAssertEqual(ChatPageWindow().start(in: items(0..<2000)), 1950)
        XCTAssertEqual(ChatPageWindow().start(in: items(0..<12)), 0)
        XCTAssertEqual(ChatPageWindow().start(in: items(0..<0)), 0)
    }

    func testEachStepUpDrawsOnePageMoreUntilNothingIsLeft() {
        var w = ChatPageWindow()
        let all = items(0..<120)
        XCTAssertTrue(w.older(in: all)); XCTAssertEqual(w.start(in: all), 20)
        XCTAssertTrue(w.older(in: all)); XCTAssertEqual(w.start(in: all), 0)
        XCTAssertFalse(w.older(in: all))
    }

    func testANewMessageTakesNoneAwayAtTheTop() {
        var w = ChatPageWindow()
        w.settle(items(0..<200), atEnd: true)
        let more = items(0..<203)
        w.settle(more, atEnd: false)
        XCTAssertEqual(more[w.start(in: more)].id, "m150")
    }

    func testOlderOnesFromARelayWaitForTheNextStep() {
        var w = ChatPageWindow()
        w.settle(items(100..<200), atEnd: false)
        let more = items(0..<200)
        w.settle(more, atEnd: false)
        XCTAssertEqual(w.start(in: more), 150)
        XCTAssertTrue(w.older(in: more)); XCTAssertEqual(w.start(in: more), 100)
    }

    func testAShortChatShowsOlderOnesAtOnce() {
        var w = ChatPageWindow()
        w.settle(items(180..<200), atEnd: true)
        let more = items(170..<200)
        w.settle(more, atEnd: true)
        XCTAssertEqual(w.start(in: more), 0)
    }

    func testBackAtTheEndALongChatGoesBackToOnePage() {
        var w = ChatPageWindow()
        let all = items(0..<2000)
        for _ in 0..<5 { _ = w.older(in: all) }
        w.settle(all, atEnd: false)
        XCTAssertEqual(w.start(in: all), 1700)
        w.settle(all, atEnd: true)
        XCTAssertEqual(w.start(in: all), 1950)
    }

    func testReachesAQuotedOrFoundMessageWithAFewBeforeIt() {
        var w = ChatPageWindow()
        let all = items(0..<2000)
        XCTAssertTrue(w.reach("m300", in: all)); XCTAssertEqual(w.start(in: all), 275)
        XCTAssertTrue(w.reach("m1990", in: all)); XCTAssertEqual(w.start(in: all), 275, "never less than before")
        XCTAssertTrue(w.reach("m3", in: all)); XCTAssertEqual(w.start(in: all), 0)
        XCTAssertFalse(w.reach("gone", in: all))
    }

    func testTheOldestDrawnOneDeletedKeepsTheRest() {
        var w = ChatPageWindow()
        let all = items(0..<200)
        w.settle(all, atEnd: false)
        let left = all.filter { $0.id != "m150" }
        XCTAssertEqual(left[w.start(in: left)].id, "m149", "still a page")
    }
}
