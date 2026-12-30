import XCTest
@testable import MediaLogic

final class DockScreenTests: XCTestCase {
    func testTheDockIsTheSameFiveInOrder() {
        XCTAssertEqual(DockScreen.allCases, [.feed, .messages, .profile, .wot, .vault])
    }

    /// Links, notifications and swipe menus go by these numbers.
    func testTabNumbersStayPut() {
        XCTAssertEqual(DockScreen.allCases.map(\.tab), [0, 1, 2, 3, 4])
    }
}
