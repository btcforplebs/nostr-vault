import XCTest
@testable import MediaLogic

/// The vault card shows the web address only while Public on the web is on.
final class VaultCardAddressTests: XCTestCase {
    private func config(_ url: String, publicOnWeb: Bool?) -> HavenConfig {
        var c = HavenConfig()
        c.relayURL = url
        c.relayPort = 3355
        c.publicOnWeb = publicOnWeb
        return c
    }

    func testPublicOffShowsTheLocalAddressNotTheOldDomain() {
        let address = config("relay.old.example", publicOnWeb: false).vaultCardAddress
        XCTAssertFalse(address.contains("old.example"))
        XCTAssertTrue(address.hasSuffix("127.0.0.1:3355"))
    }

    func testPublicOnShowsTheDomain() {
        XCTAssertEqual(config("relay.old.example", publicOnWeb: true).vaultCardAddress, "wss://relay.old.example")
    }

    func testNeverTouchedKeepsTodaysDomain() {
        XCTAssertEqual(config("relay.old.example", publicOnWeb: nil).vaultCardAddress, "wss://relay.old.example")
    }

    func testNoDomainIsLocal() {
        let c = config("", publicOnWeb: false)
        XCTAssertEqual(c.vaultCardAddress, c.nostrURL)
    }
}
