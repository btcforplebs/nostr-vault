import XCTest
@testable import MediaLogic

/// S31: a new address for this Mac's vault left the old one in the owner's
/// public lists.
final class OwnDomainChangeTests: XCTestCase {
    private func config(_ url: String, publicOnWeb: Bool?) -> HavenConfig {
        var c = HavenConfig.default
        c.relayURL = url
        c.publicOnWeb = publicOnWeb
        return c
    }

    private func mac(_ host: String) -> DesktopVault {
        config(host, publicOnWeb: true).thisMacVault(meshNpub: nil, name: "Mac")
    }

    func testAListedAddressChangesTheLists() {
        XCTAssertEqual(OwnDomainChange.from(config("old.example.com", publicOnWeb: true), to: "new.example.com"),
                       .init(publicOnWeb: true, updatesLists: true))
        XCTAssertEqual(OwnDomainChange.from(config("old.example.com", publicOnWeb: nil), to: "new.example.com"),
                       .init(publicOnWeb: nil, updatesLists: true), "listed before the switch existed")
        XCTAssertEqual(OwnDomainChange.from(config("old.example.com", publicOnWeb: true), to: ""),
                       .init(publicOnWeb: true, updatesLists: true), "cleared")
        XCTAssertEqual(OwnDomainChange.from(config("", publicOnWeb: true), to: "new.example.com"),
                       .init(publicOnWeb: true, updatesLists: true), "switch on, waiting for a domain")
    }

    func testNothingIsPublishedWhenItIsNotListed() {
        XCTAssertFalse(OwnDomainChange.from(config("old.example.com", publicOnWeb: false), to: "new.example.com").updatesLists)
        XCTAssertFalse(OwnDomainChange.from(config("old.example.com", publicOnWeb: true), to: "wss://OLD.example.com/").updatesLists)
        XCTAssertEqual(OwnDomainChange.from(config("127.0.0.1:3355", publicOnWeb: nil), to: "").publicOnWeb, nil)
    }

    /// Typing a first address never makes it public by itself.
    func testAFirstAddressIsNotPublic() {
        XCTAssertEqual(OwnDomainChange.from(config("127.0.0.1:3355", publicOnWeb: nil), to: "new.example.com"),
                       .init(publicOnWeb: false, updatesLists: false))
    }

    /// Nor does going from an address that was never listed to a real one.
    func testAHomeNetworkOrIPAddressWasNeverPublic() {
        for old in ["192.168.1.20", "studio.local:3355", "203.0.113.7"] {
            XCTAssertEqual(OwnDomainChange.from(config(old, publicOnWeb: nil), to: "new.example.com"),
                           .init(publicOnWeb: false, updatesLists: false), old)
            XCTAssertTrue(OwnDomainChange.from(config(old, publicOnWeb: true), to: "new.example.com").updatesLists, old)
        }
    }

    func testTheNewAddressReplacesTheOldInOneEdit() {
        let new = mac("new.example.com")
        let relays = [["r", "wss://old.example.com/", "write"], ["r", "wss://nos.lol"], ["fipsmesh", "fipsmesh://x/", "write"]]
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com"], with: new, in: .relays, tags: relays, vaults: [new]),
                       .tags([["r", "wss://new.example.com"], ["r", "wss://nos.lol"], ["fipsmesh", "fipsmesh://x/", "write"]]))
        // Its only entry: turning off, then on, would have been refused.
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com"], with: new, in: .inbox,
                                                       tags: [["relay", "wss://old.example.com/inbox"]], vaults: [new]),
                       .tags([["relay", "wss://new.example.com/inbox"]]))
    }

    func testTakingTheLastAddressOutIsRefused() {
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com"], with: nil, in: .inbox,
                                                       tags: [["relay", "wss://old.example.com/inbox"]], vaults: []),
                       .refused(.inbox))
    }

    func testAListAlreadyRightIsNotSignedAgain() {
        let new = mac("new.example.com")
        let tags = [["r", "wss://nos.lol"], ["r", "wss://new.example.com"]]
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com", "new.example.com"], with: new, in: .relays,
                                                       tags: tags, vaults: [new]), .tags(tags))
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com"], with: nil, in: .relays, tags: nil, vaults: []), .tags([]))
    }

    /// The old address now belongs to another Vault: its entry stays.
    func testAnotherVaultsAddressStays() {
        let new = mac("new.example.com")
        let other = DesktopVault(id: "other", name: "Studio", kind: .mac, meshNpub: nil,
                                 httpsURL: "https://old.example.com", order: 0)
        let tags = [["r", "wss://old.example.com"]]
        XCTAssertEqual(DesktopVaultsLists.replacingWeb(["old.example.com"], with: new, in: .relays, tags: tags, vaults: [other, new]),
                       .tags(tags + [["r", "wss://new.example.com"]]))
    }
}
