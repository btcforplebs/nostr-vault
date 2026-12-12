import XCTest
@testable import MediaLogic

final class MinibitsRulesTests: XCTestCase {
    private let minibits = "nostr+walletconnect://abc123?relay=wss://relay.minibits.cash&secret=00ff&lud16=me@minibits.cash"
    private let alby = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff"

    func testWaitsFitMinibitsWakeWindow() {
        XCTAssertEqual(MinibitsRules.connectTestWait, 45)
        XCTAssertEqual(MinibitsRules.readWait, 35)
        XCTAssertGreaterThan(MinibitsRules.readWait, 30, "longer than Minibits' 30 s wake window")
    }

    func testIsMinibitsByRelayHost() {
        XCTAssertTrue(MinibitsRules.isMinibits(minibits))
        XCTAssertTrue(MinibitsRules.isMinibits(minibits.replacingOccurrences(of: "relay.minibits.cash", with: "RELAY.Minibits.cash")))
        XCTAssertFalse(MinibitsRules.isMinibits(alby))
        XCTAssertFalse(MinibitsRules.isMinibits(""))
    }

    func testWordsNameMinibitsOnlyForMinibits() {
        XCTAssertEqual(MinibitsRules.checkingLabel(minibits), "Waking up Minibits…")
        XCTAssertEqual(MinibitsRules.checkingLabel(alby), "Checking…")
        XCTAssertTrue(MinibitsRules.connectTimedOut(minibits).hasSuffix("Open Minibits and try again."))
        XCTAssertTrue(MinibitsRules.connectTimedOut(minibits).contains("wasn't saved"))
        XCTAssertFalse(MinibitsRules.connectTimedOut(alby).contains("Minibits"))
        XCTAssertEqual(MinibitsRules.readTimedOut(minibits, onPhone: true), "Minibits didn't answer. Open Minibits, then pull to refresh.")
        XCTAssertEqual(MinibitsRules.readTimedOut(minibits, onPhone: false), "Minibits didn't answer. Open Minibits on your phone, then refresh.")
        XCTAssertFalse(MinibitsRules.readTimedOut(alby, onPhone: true).contains("Minibits"))
        XCTAssertFalse(MinibitsRules.readTimedOut(alby, onPhone: false).contains("pull"))
        XCTAssertNotNil(MinibitsRules.spendableNote(minibits))
        XCTAssertNil(MinibitsRules.spendableNote(alby))
    }

    func testBalanceAge() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(MinibitsRules.balanceAge(since: now.addingTimeInterval(-20), now: now), "as of just now")
        XCTAssertEqual(MinibitsRules.balanceAge(since: now.addingTimeInterval(-245), now: now), "as of 4 min ago")
        XCTAssertEqual(MinibitsRules.balanceAge(since: now.addingTimeInterval(-7_300), now: now), "as of 2 h ago")
        XCTAssertEqual(MinibitsRules.balanceAge(since: now.addingTimeInterval(-200_000), now: now), "as of 2 d ago")
        XCTAssertEqual(MinibitsRules.balanceAge(since: now.addingTimeInterval(60), now: now), "as of just now", "clock skew")
    }

    func testOnlyAnUnansweredMinibitsZapIsNeverReceived() {
        XCTAssertEqual(MinibitsRules.unansweredZapEnd(walletReplied: false, uri: minibits), .neverReceived)
        XCTAssertEqual(MinibitsRules.unansweredZapEnd(walletReplied: true, uri: minibits), .unconfirmed,
                       "a reply without a preimage may have paid")
        XCTAssertEqual(MinibitsRules.unansweredZapEnd(walletReplied: false, uri: alby), .unconfirmed)
    }

    func testPayMetadataCarriesTheExactZapRequest() {
        let json = #"{"id":"x","kind":9734,"content":"great post","tags":[["p","y"]]}"#
        XCTAssertEqual(MinibitsRules.payMetadata(zapRequestJSON: json), ["nostr": json])
        XCTAssertNil(MinibitsRules.payMetadata(zapRequestJSON: nil))
        XCTAssertNil(MinibitsRules.payMetadata(zapRequestJSON: ""))
    }
}
