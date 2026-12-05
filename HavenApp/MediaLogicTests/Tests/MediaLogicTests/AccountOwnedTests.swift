import XCTest
@testable import MediaLogic

/// V-A8: what was read for one account is not shown for the next.
final class AccountOwnedTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    func testAfterASwitchTheLeftAccountsValueIsNotShown() {
        let held = AccountOwned(owner: a, value: true)
        XCTAssertEqual(held.value(for: a), true)
        XCTAssertNil(held.value(for: b))
    }

    func testOwnerMatchIgnoresCase() {
        XCTAssertEqual(AccountOwned(owner: a.uppercased(), value: 3).value(for: a), 3)
        XCTAssertEqual(AccountOwned(owner: a, value: 3).value(for: a.uppercased()), 3)
    }
}
