import XCTest
@testable import MediaLogic

/// DOCK-P1: a hold redraws the button it opened from, not every dock button.
final class DockHoldFollowTests: XCTestCase {
    func testOtherButtonsIgnoreTheMenu() {
        XCTAssertFalse(DockHoldFollow.mirror(open: true, openedHere: false))
        XCTAssertFalse(DockHoldFollow.mirror(open: false, openedHere: false))
    }

    func testTheHoldingButtonFollowsOpenAndClose() {
        XCTAssertTrue(DockHoldFollow.mirror(open: true, openedHere: true))
        XCTAssertFalse(DockHoldFollow.mirror(open: false, openedHere: true))
    }

    func testAMenuLeftUpAfterLettingGoStillShutsOnTheButton() {
        // tapOpensMenu: the finger lifts (openedHere false) with the menu up.
        XCTAssertFalse(DockHoldFollow.mirror(open: false, openedHere: false))
    }
}
