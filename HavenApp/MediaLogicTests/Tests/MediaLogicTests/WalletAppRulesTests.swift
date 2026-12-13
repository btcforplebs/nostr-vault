import XCTest
@testable import MediaLogic

final class WalletAppRulesTests: XCTestCase {
    private let minibits = "nostr+walletconnect://abc123?relay=wss://relay.minibits.cash&secret=00ff&lud16=me@minibits.cash"
    private let alby = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff"
    /// Zeus's default relay is Alby's: only the paste button tells it apart.
    private let zeus = "nostr+walletconnect://abc123?relay=wss://relay.getalby.com/v1&secret=00ff&lud16=me@zeuspay.com"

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

    func testAppComesFromTheTagThenTheRelay() {
        XCTAssertEqual(WalletAppRules.app(uri: zeus, tag: .zeus), .zeus)
        XCTAssertEqual(WalletAppRules.app(uri: zeus, tag: nil), .other, "a Zeus link can't be told from its link")
        XCTAssertEqual(WalletAppRules.app(uri: zeus, tag: .other), .other)
        XCTAssertEqual(WalletAppRules.app(uri: minibits, tag: nil), .minibits, "old Minibits links keep their words")
        XCTAssertEqual(WalletAppRules.app(uri: minibits, tag: .other), .minibits)
        XCTAssertEqual(WalletAppRules.app(uri: minibits, tag: .zeus), .zeus, "the paste button wins")
    }

    func testWordsNameTheWalletApp() {
        XCTAssertEqual(WalletAppRules.checkingLabel(.zeus), "Checking Zeus…")
        XCTAssertEqual(WalletAppRules.checkingLabel(.minibits), "Waking up Minibits…")
        XCTAssertEqual(WalletAppRules.checkingLabel(.other), "Checking…")
        XCTAssertEqual(WalletAppRules.connectTimedOut(.zeus, onPhone: true),
                       "Zeus didn't answer, so the link wasn't saved. Open Zeus, leave it in the background (don't swipe it away), and try again.")
        XCTAssertTrue(WalletAppRules.connectTimedOut(.zeus, onPhone: false).contains("on your phone"))
        XCTAssertTrue(WalletAppRules.connectTimedOut(.minibits).hasSuffix("Open Minibits and try again."))
        XCTAssertFalse(WalletAppRules.connectTimedOut(.other).contains("Minibits"))
        XCTAssertEqual(WalletAppRules.readTimedOut(.zeus, onPhone: true), "Zeus didn't answer. Open Zeus, then pull to refresh.")
        XCTAssertEqual(WalletAppRules.readTimedOut(.minibits, onPhone: true), "Minibits didn't answer. Open Minibits, then pull to refresh.")
        XCTAssertEqual(WalletAppRules.readTimedOut(.minibits, onPhone: false), "Minibits didn't answer. Open Minibits on your phone, then refresh.")
        XCTAssertFalse(WalletAppRules.readTimedOut(.other, onPhone: false).contains("pull"))
    }

    /// M6: Zeus's get_balance is the budget left, not the wallet.
    func testSpendableNotes() {
        XCTAssertEqual(WalletAppRules.spendableNote(.zeus), "Zeus shares what's left of the budget you gave Nostr Vault.")
        XCTAssertEqual(WalletAppRules.spendableNote(.minibits), "Minibits shares what one mint can pay.")
        XCTAssertNil(WalletAppRules.spendableNote(.other))
    }

    /// Z1: a Zeus connection past its expiry answers RESTRICTED.
    func testExpiredZeusConnection() {
        let words = "Your Zeus connection expired or was deleted. Make a new one in Zeus and paste it."
        XCTAssertEqual(WalletAppRules.expiredConnection(code: "RESTRICTED", app: .zeus), words)
        XCTAssertEqual(WalletAppRules.expiredConnection(code: "UNAUTHORIZED", app: .zeus), words)
        XCTAssertNil(WalletAppRules.expiredConnection(code: "INSUFFICIENT_BALANCE", app: .zeus))
        XCTAssertNil(WalletAppRules.expiredConnection(code: nil, app: .zeus))
        XCTAssertNil(WalletAppRules.expiredConnection(code: "RESTRICTED", app: .other), "other wallets: a pay-only link")
        XCTAssertNil(WalletAppRules.expiredConnection(code: "RESTRICTED", app: .minibits))
    }

    func testBalanceAge() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-20), now: now), "as of just now")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-245), now: now), "as of 4 min ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-7_300), now: now), "as of 2 h ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(-200_000), now: now), "as of 2 d ago")
        XCTAssertEqual(WalletAppRules.balanceAge(since: now.addingTimeInterval(60), now: now), "as of just now", "clock skew")
    }

    func testAnUnansweredZeusOrMinibitsZapIsNeverReceived() {
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: false, app: .zeus), .neverReceived(.zeus))
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: false, app: .minibits), .neverReceived(.minibits))
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: true, app: .zeus), .unconfirmed,
                       "a reply without a preimage may have paid")
        XCTAssertEqual(WalletAppRules.unansweredZapEnd(walletReplied: false, app: .other), .unconfirmed)
        XCTAssertEqual(WalletAppRules.neverReceivedTitle(.zeus), "Zeus never got this zap")
        XCTAssertEqual(WalletAppRules.neverReceivedMessage(.zeus), "Zeus never got this zap. Open Zeus and zap again.")
        XCTAssertEqual(WalletAppRules.neverReceivedMessage(.minibits), "Minibits never got this zap. Open Minibits and zap again.")
    }

    func testPayMetadataCarriesTheExactZapRequest() {
        let json = #"{"id":"x","kind":9734,"content":"great post","tags":[["p","y"]]}"#
        XCTAssertEqual(WalletAppRules.payMetadata(zapRequestJSON: json), ["nostr": json])
        XCTAssertNil(WalletAppRules.payMetadata(zapRequestJSON: nil))
        XCTAssertNil(WalletAppRules.payMetadata(zapRequestJSON: ""))
    }

    /// The 6 Zeus cards, in step with Android and web (Tao, Tara).
    func testWalletTutorialIsZeus() {
        let cards = TutorialContent.walletConnect
        XCTAssertEqual(cards.map(\.title), ["Zaps need a wallet", "Set up Zeus", "Add some sats",
                                            "Make the connection", "Keep Zeus listening", "Paste it here"])
        XCTAssertFalse(cards.contains { $0.body.contains("Minibits") })
        XCTAssertTrue(cards[4].body.contains("quiet sound") && cards[4].body.contains("Live Activity"))
        XCTAssertTrue(cards[5].body.contains("Paste link from Zeus"))
    }
}
