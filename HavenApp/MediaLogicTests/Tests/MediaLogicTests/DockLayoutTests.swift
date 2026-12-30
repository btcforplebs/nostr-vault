import XCTest
@testable import MediaLogic

final class DockLayoutTests: XCTestCase {
    func testNothingSavedIsTheDockAsItWas() {
        XCTAssertEqual(DockLayout(saved: nil).shown, [.feed, .messages, .profile, .wot, .vault])
        XCTAssertEqual(DockLayout(saved: nil).hidden, [.relays])
    }

    /// Links, notifications and swipe menus use these numbers.
    func testEachScreenKeepsItsTabNumberInAnyOrder() {
        XCTAssertEqual(DockScreen.allCases.map(\.tab), [0, 1, 2, 3, 4, 5])
        let moved = DockLayout.standard.moving(from: IndexSet(integer: 4), to: 0)
        XCTAssertEqual(moved.shown.map(\.tab), [4, 0, 1, 2, 3])
    }

    func testSwapAScreenForRelaysAndKeepItAcrossARestart() {
        let edited = DockLayout.standard.removing(.wot).adding(.relays)
        XCTAssertEqual(edited.shown, [.feed, .messages, .profile, .vault, .relays])
        XCTAssertEqual(edited.hidden, [.wot])
        XCTAssertEqual(DockLayout(saved: edited.saved), edited)
    }

    func testVaultCannotGo() {
        XCTAssertEqual(DockLayout.standard.removing(.vault), .standard)
        XCTAssertEqual(DockLayout(saved: "").shown, [.vault])
        XCTAssertEqual(DockLayout(saved: "feed,messages,profile,wot,relays").shown,
                       [.feed, .messages, .profile, .wot, .vault])
        XCTAssertEqual(DockLayout(DockScreen.allCases.filter { $0 != .vault } + [.vault]).shown,
                       [.feed, .messages, .profile, .wot, .vault])
    }

    func testAFullDockTakesNoMore() {
        XCTAssertTrue(DockLayout.standard.isFull)
        XCTAssertEqual(DockLayout.standard.adding(.relays), .standard)
    }

    func testMoves() {
        let dock = DockLayout.standard
        XCTAssertEqual(dock.moving(from: IndexSet(integer: 0), to: 5).shown, [.messages, .profile, .wot, .vault, .feed])
        XCTAssertEqual(dock.moving(from: IndexSet(integer: 3), to: 1).shown, [.feed, .wot, .messages, .profile, .vault])
        XCTAssertEqual(dock.moving(from: IndexSet(integer: 9), to: 1), dock)
    }

    func testRepeatsAndUnknownNamesDropOut() {
        XCTAssertEqual(DockLayout(saved: "vault,vault,nope,feed").shown, [.vault, .feed])
    }

    func testOpensOnFeedWhileItIsInTheDock() {
        XCTAssertEqual(DockLayout(saved: "relays,feed,vault").start, .feed)
        XCTAssertEqual(DockLayout(saved: "relays,vault").start, .relays)
    }
}
