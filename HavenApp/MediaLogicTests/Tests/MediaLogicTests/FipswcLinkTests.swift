import XCTest
@testable import MediaLogic

/// `nostr+fipswc://` parse rules, kept byte for byte with the Zeus fork's
/// `parseFipswcLink` (REPOS/zeus-tal-fipswc `utils/FipsWalletDoorUtils.test.ts`,
/// same W / S / NPUB vectors).
final class FipswcLinkTests: XCTestCase {
    let W = "b889ff5b1513b641e2a139f661a661364979c5beee91842f8f0ef42ab558e9d4"
    let S = "71a8c14c1407c113601079c4302dab36460f0ccd0ad506f1f2dc73b5100e4f3c"
    let NPUB = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"

    func testParsesZeusLink() {
        let link = FipswcLink.parse("nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)&lud16=me%40zeuspay.com")
        XCTAssertEqual(link, FipswcLink(walletPubkey: W, fipsNode: NPUB, fipsPort: 4847, secret: S, lud16: "me@zeuspay.com"))
    }

    func testCaseAndShapeLikeZeus() {
        let upper = "NOSTR+FIPSWC://\(W.uppercased())/?FIPS=\(NPUB.uppercased())&Fips_Port=5000&SECRET=\(S.uppercased())"
        XCTAssertEqual(FipswcLink.parse("  \(upper)\n"),
                       FipswcLink(walletPubkey: W, fipsNode: NPUB, fipsPort: 5000, secret: S, lud16: nil))
        // Empty parts are skipped, unknown keys ignored.
        XCTAssertNotNil(FipswcLink.parse("nostr+fipswc://\(W)?&fips=\(NPUB)&&fips_port=4847&secret=\(S)&name=Zeus"))
    }

    /// A relay= part is ignored: this link never dials a relay.
    func testRelayIsIgnored() {
        let link = FipswcLink.parse("nostr+fipswc://\(W)?relay=wss%3A%2F%2Frelay.example&fips=\(NPUB)&fips_port=4847&secret=\(S)")
        XCTAssertEqual(link?.fipsNode, NPUB)
    }

    func testRefusals() {
        let bad: [(String, String)] = [
            ("old scheme", "nostr+walletconnect://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)"),
            ("no secret", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847"),
            ("no port", "nostr+fipswc://\(W)?fips=\(NPUB)&secret=\(S)"),
            ("port below range", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=80&secret=\(S)"),
            ("port above range", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=49152&secret=\(S)"),
            ("port not digits", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=+4847&secret=\(S)"),
            ("bad npub", "nostr+fipswc://\(W)?fips=npub1abc&fips_port=4847&secret=\(S)"),
            ("bad wallet", "nostr+fipswc://zz?fips=\(NPUB)&fips_port=4847&secret=\(S)"),
            ("short secret", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=abcd"),
            ("dup fips", "nostr+fipswc://\(W)?fips=\(NPUB)&fips=\(NPUB)&fips_port=4847&secret=\(S)"),
            ("dup port any case", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&FIPS_PORT=4848&secret=\(S)"),
            ("dup secret", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)&secret=\(S)"),
            ("part without =", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)&x"),
            ("bad escape", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)&lud16=%zz"),
            ("fragment", "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)#x"),
            ("no query", "nostr+fipswc://\(W)"),
            ("path", "nostr+fipswc://\(W)/x?fips=\(NPUB)&fips_port=4847&secret=\(S)"),
        ]
        for (why, link) in bad { XCTAssertNil(FipswcLink.parse(link), why) }
    }

    /// A broken FIPSWC link is still named as one, so it fails as FIPSWC and
    /// is never read as a relay link.
    func testNames() {
        XCTAssertTrue(FipswcLink.names(" Nostr+FipsWC://broken"))
        XCTAssertTrue(FipswcLink.names("nostr+fipswc:\(W)"))
        XCTAssertFalse(FipswcLink.names("nostr+walletconnect://\(W)?relay=wss://r&secret=\(S)"))
    }

    /// Flow A: Zeus's wake link, with the only return scheme Zeus allows.
    func testWakeURL() {
        XCTAssertEqual(FipswcLink.wakeURL, "zeusln://fipswc?return=nostrvault%3A%2F%2Fwallet")
        XCTAssertFalse(FipswcLink.wakeURL.contains(S))
    }

    func testDefaultPort() { XCTAssertEqual(FipswcLink.defaultPort, 4847) }

    /// Never backed up: the 30078 slot is account-key-signed and relay-published.
    func testNeverBackedUp() {
        let link = "nostr+fipswc://\(W)?fips=\(NPUB)&fips_port=4847&secret=\(S)"
        XCTAssertTrue(NWCBackup.isMeshOnly(link))
        XCTAssertNil(NWCBackup.plaintext(forSaving: link))
        XCTAssertNil(NWCBackup.walletString(fromDecrypted: link))
        XCTAssertEqual(NWCBackup.meshOnlyText, "Mesh wallets aren't backed up. Pair again on a new device.")
        let relay = "nostr+walletconnect://\(W)?relay=wss%3A%2F%2Frelay.example&secret=\(S)"
        XCTAssertFalse(NWCBackup.isMeshOnly(relay))
        XCTAssertEqual(NWCBackup.plaintext(forSaving: relay), relay)
    }
}
