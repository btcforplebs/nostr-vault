import XCTest
@testable import MediaLogic

/// V-A3: the Mac window routes every Vault page request, the Vault list too.
final class VaultOpenRequestsTests: XCTestCase {
    func testTheVaultListRequestIsRouted() {
        XCTAssertTrue(VaultOpenRequests.names.contains(.havenOpenRelayActivity))
    }

    func testEveryPageIsRoutedOnce() {
        let names = VaultOpenRequests.names
        XCTAssertEqual(Set(names).count, names.count)
        for name in [Notification.Name.havenOpenRelayNotes, .havenOpenRelayLikes, .havenOpenRelayZaps, .havenOpenRelayFollowers] {
            XCTAssertTrue(names.contains(name), name.rawValue)
        }
    }
}
