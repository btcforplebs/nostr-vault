import XCTest
@testable import MediaLogic

/// V-A6: a notification's wait never opens its note after the person moved on.
final class VaultFocusWaitTests: XCTestCase {
    private enum Page { case activity, likes }

    func testHoldsWhileThePersonStaysPut() {
        let wait = VaultFocusWait(page: Page.likes, account: "ABC")
        XCTAssertTrue(wait.holds(page: .likes, account: "abc", openedSomething: false))
    }

    func testMovingOnEndsTheWait() {
        let wait = VaultFocusWait(page: Page.likes, account: "abc")
        XCTAssertFalse(wait.holds(page: .activity, account: "abc", openedSomething: false))
        XCTAssertFalse(wait.holds(page: .likes, account: "def", openedSomething: false))
        XCTAssertFalse(wait.holds(page: .likes, account: "abc", openedSomething: true))
    }
}
