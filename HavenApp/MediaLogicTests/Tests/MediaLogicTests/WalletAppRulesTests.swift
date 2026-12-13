import XCTest
@testable import MediaLogic

final class WalletAppRulesTests: XCTestCase {
    private let minibits = "nostr+walletconnect://abc123?relay=wss://relay.minibits.cash&secret=00ff&lud16=me@minibits.cash"
    private let alby = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff"

    func testWaitsFitMinibitsWakeWindow() {
        XCTAssertEqual(WalletAppRules.connectTestWait, 45)
        XCTAssertEqual(WalletAppRules.readWait, 35)
        XCTAssertGreaterThan(WalletAppRules.readWait, 30, "longer than Minibits' 30 s wake window")
    }

    func testIsMinibitsByRelayHost() {
        XCTAssertTrue(WalletAppRules.isMinibits(minibits))
        XCTAssertTrue(WalletAppRules.isMinibits(minibits.replacingOccurrences(of: "relay.minibits.cash", with: "RELAY.Minibits.cash")))
        XCTAssertFalse(WalletAppRules.isMinibits(alby))
        XCTAssertFalse(WalletAppRules.isMinibits(""))
    }

    func testWordsNameMinibitsOnlyForMinibits() {
        XCTAssertEqual(WalletAppRules.checkingLabel(minibits), "Waking up Minibits…")
        XCTAssertEqual(WalletAppRules.checkingLabel(alby), "Checking…")
        XCTAssertTrue(WalletAppRules.connectTimedOut(minibits).hasSuffix("Open Minibits and try again."))
        XCTAssertTrue(WalletAppRules.connectTimedOut(minibits).contains("wasn't saved"))
        XCTAssertFalse(WalletAppRules.connectTimedOut(alby).contains("Minibits"))
        XCTAssertEqual(WalletAppRules.readTimedOut(minibits, onPhone: true), "Minibits didn't answer. Open Minibits, then pull to refresh.")
        XCTAssertEqual(WalletAppRules.readTimedOut(minibits, onPhone: false), "Minibits didn't answer. Open Minibits on your phone, then refresh.")
        XCTAssertFalse(WalletAppRules.readTimedOut(alby, onPhone: true).contains("Minibits"))
        XCTAssertFalse(WalletAppRules.readTimedOut(alby, onPhone: false).contains("pull"))
        XCTAssertNotNil(WalletAppRules.spendableNote(minibits))
        XCTAssertNil(WalletAppRules.spendableNote(alby))
    }

    func testBalanceAge() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-20), now: now), "as of just now")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-245), now: now), "as of 4 min ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-7_300), now: now), "as of 2 h ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-200_000), now: now), "as of 2 d ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(60), now: now), "as of just now", "clock skew")
    }

    func testOnlyAnUnansweredMinibitsZapIsNeverReceived() {
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: false, uri: minibits), .neverReceived)
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: true, uri: minibits), .unconfirmed,
                       "a reply without a preimage may have paid")
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: false, uri: alby), .unconfirmed)
    }

    func testPayMetadataCarriesTheExactZapRequest() {
        let json = #"{"id":"x","kind":9734,"content":"great post","tags":[["p","y"]]}"#
        XCTAssertEqual(WalletAppRules.payMetadata(zapRequestJSON: json), ["nostr": json])
        XCTAssertNil(WalletAppRules.payMetadata(zapRequestJSON: nil))
        XCTAssertNil(WalletAppRules.payMetadata(zapRequestJSON: ""))
    }
}
