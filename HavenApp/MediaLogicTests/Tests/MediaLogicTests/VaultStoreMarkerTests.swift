import XCTest
@testable import MediaLogic

/// The feed-before-Vault lag: the Vault re-reads its store when the engine
/// says a note of yours (or a whitelisted account's) landed, or a catch-up
/// round ended, and the feed's injection refresh waits for the relay's OK.
final class VaultStoreMarkerTests: XCTestCase {
    private func batch(_ line: String) -> RelayLogParser.BatchedStateUpdate {
        var b = RelayLogParser.BatchedStateUpdate()
        RelayLogParser.collectStateChanges(from: line, into: &b)
        return b
    }

    /// The exact lines haven-go vault_markers.go writes.
    func testEngineMarkersMoveTheVault() {
        let stored = batch("2026/12/02 21:40:00 📤 owner note stored kind=1 id=abc via=negentropy")
        XCTAssertTrue(stored.vaultStoreChanged)
        XCTAssertTrue(RelayLogParser.isCritical(stored))
        XCTAssertTrue(batch("2026/12/02 21:40:01 🔄 sync round done").vaultStoreChanged)
        // Not an inbox line: the red dot stays off for your own notes.
        XCTAssertTrue(stored.inboxActivityKinds.isEmpty)
        XCTAssertFalse(batch("📢 owner catch-up pull since 2026-12-02T20:00:00Z on 3 relays").vaultStoreChanged)
    }

    func testFirstOKPostsAfterTheSettle() {
        let now = Date(timeIntervalSince1970: 1_000)
        let fire = InjectionNotifyGate.fireDate(now: now, lastPost: .distantPast, pending: nil)
        XCTAssertEqual(fire, now.addingTimeInterval(InjectionNotifyGate.settle))
    }

    /// The old leading-edge throttle dropped this OK; now it posts at the
    /// end of the gap.
    func testOKInsideTheGapPostsAtItsEnd() {
        let last = Date(timeIntervalSince1970: 1_000)
        let now = last.addingTimeInterval(5)
        let fire = InjectionNotifyGate.fireDate(now: now, lastPost: last, pending: nil)
        XCTAssertEqual(fire, last.addingTimeInterval(InjectionNotifyGate.minGap))
    }

    func testPendingPostCoversLaterOKs() {
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(InjectionNotifyGate.fireDate(now: now, lastPost: .distantPast, pending: now.addingTimeInterval(1)))
    }

    func testOnlyAcceptedOKCounts() {
        XCTAssertTrue(InjectionNotifyGate.isAcceptedOK(#"["OK","abc",true,""]"#))
        XCTAssertTrue(InjectionNotifyGate.isAcceptedOK(#"["OK","abc",true,"duplicate: have it"]"#))
        XCTAssertFalse(InjectionNotifyGate.isAcceptedOK(#"["OK","abc",false,"blocked: no"]"#))
        XCTAssertFalse(InjectionNotifyGate.isAcceptedOK(#"["EVENT","sub",{}]"#))
        XCTAssertFalse(InjectionNotifyGate.isAcceptedOK(#"["NOTICE","OK"]"#))
    }
}
