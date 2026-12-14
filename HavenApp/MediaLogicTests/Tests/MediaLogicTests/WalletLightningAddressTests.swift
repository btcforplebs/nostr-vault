import XCTest
@testable import MediaLogic

final class WalletLightningAddressTests: XCTestCase {
    private let zeus = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff&lud16=Me@ZeusPay.com"
    private let none = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff"
    private let me = "aabb"

    func testReadsLud16FromLink() {
        XCTAssertEqual(WalletLightningAddress.fromLink(zeus), "me@zeuspay.com")
        XCTAssertEqual(WalletLightningAddress.fromLink(zeus.replacingOccurrences(of: "://", with: ":")), "me@zeuspay.com")
        XCTAssertEqual(WalletLightningAddress.fromLink(none + "&lud16=me%40minibits.cash"), "me@minibits.cash")
        XCTAssertNil(WalletLightningAddress.fromLink(none))
        XCTAssertNil(WalletLightningAddress.fromLink("https://x.com/?lud16=me@zeuspay.com"))
    }

    func testRejectsNonAddresses() {
        for bad in ["me", "@zeuspay.com", "me@", "me@zeuspay", "a@b@c.com", "me @zeuspay.com", "me@.com"] {
            XCTAssertNil(WalletLightningAddress.fromLink(none + "&lud16=" + (bad.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? bad)), bad)
        }
    }

    func testOffersOnlyANewAddress() {
        XCTAssertEqual(WalletLightningAddress.offer(uri: zeus, profileLud16: nil, dismissed: [], account: me), "me@zeuspay.com")
        XCTAssertEqual(WalletLightningAddress.offer(uri: zeus, profileLud16: "old@getalby.com", dismissed: [], account: me), "me@zeuspay.com")
        XCTAssertNil(WalletLightningAddress.offer(uri: zeus, profileLud16: " ME@zeuspay.com ", dismissed: [], account: me))
        XCTAssertNil(WalletLightningAddress.offer(uri: none, profileLud16: nil, dismissed: [], account: me))
    }

    func testNotNowIsPerAccountAndAddress() {
        let defaults = UserDefaults(suiteName: "WalletLightningAddressTests")!
        defaults.removePersistentDomain(forName: "WalletLightningAddressTests")
        WalletLightningAddress.dismiss(account: "AABB", address: "me@zeuspay.com", defaults: defaults)
        let dismissed = WalletLightningAddress.dismissed(defaults: defaults)
        XCTAssertNil(WalletLightningAddress.offer(uri: zeus, profileLud16: nil, dismissed: dismissed, account: me))
        XCTAssertNotNil(WalletLightningAddress.offer(uri: zeus, profileLud16: nil, dismissed: dismissed, account: "ccdd"))
        let other = none + "&lud16=you@zeuspay.com"
        XCTAssertEqual(WalletLightningAddress.offer(uri: other, profileLud16: nil, dismissed: dismissed, account: me), "you@zeuspay.com")
    }

    func testTypedAddressCheck() {
        XCTAssertNil(WalletLightningAddress.typedProblem(""))
        XCTAssertNil(WalletLightningAddress.typedProblem("  "))
        XCTAssertNil(WalletLightningAddress.typedProblem(" me@zeuspay.com\n"))
        XCTAssertNil(WalletLightningAddress.typedProblem("Me@ZeusPay.com"))
        for bad in ["me", "me@", "@zeuspay.com", "me@zeuspay", "me @zeuspay.com", "a@b@c.com", "me@.com"] {
            XCTAssertNotNil(WalletLightningAddress.typedProblem(bad), bad)
        }
    }

    /// The Wallet screen saves lud16 alone; Edit Profile no longer sends it.
    /// Either way every other field the relays have survives.
    func testLud16OnlySaveAndProfileSaveWithoutIt() {
        let base: [String: Any] = ["name": "sat", "about": "hi", "lud16": "old@x.com", "lud06": "lnurl1x", "custom": 7]
        let wallet = ProfileMetadataMerge.merge(base: base, initial: ["lud16": "old@x.com"], edited: ["lud16": "new@y.com"])
        XCTAssertEqual(wallet["lud16"] as? String, "new@y.com")
        XCTAssertEqual(wallet["name"] as? String, "sat")
        XCTAssertEqual(wallet["lud06"] as? String, "lnurl1x")
        XCTAssertEqual(wallet["custom"] as? Int, 7)
        let cleared = ProfileMetadataMerge.merge(base: base, initial: ["lud16": "old@x.com"], edited: ["lud16": ""])
        XCTAssertNil(cleared["lud16"])
        let profile = ProfileMetadataMerge.merge(base: base, initial: ["about": "hi"], edited: ["about": "bye"])
        XCTAssertEqual(profile["lud16"] as? String, "old@x.com")
        XCTAssertEqual(profile["about"] as? String, "bye")
    }
}

