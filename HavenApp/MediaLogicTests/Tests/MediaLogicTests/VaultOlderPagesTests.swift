import XCTest
@testable import MediaLogic

/// V-A4: an ended scope belongs to the account it ended for.
final class VaultOlderPagesTests: XCTestCase {
    private enum Scope { case articles, highlights }

    func testEndedForOneAccountNotForTheNext() {
        var pages = VaultOlderPages<Scope>()
        pages.end(.articles, account: "AAA")
        XCTAssertTrue(pages.hasEnded(.articles, account: "aaa"))
        XCTAssertFalse(pages.hasEnded(.articles, account: "bbb"))
        XCTAssertFalse(pages.hasEnded(.highlights, account: "aaa"))
    }

    func testResetClearsEveryAccount() {
        var pages = VaultOlderPages<Scope>()
        pages.end(.articles, account: "a")
        pages.end(.highlights, account: "b")
        pages.reset()
        XCTAssertFalse(pages.hasEnded(.articles, account: "a"))
        XCTAssertFalse(pages.hasEnded(.highlights, account: "b"))
    }
}
