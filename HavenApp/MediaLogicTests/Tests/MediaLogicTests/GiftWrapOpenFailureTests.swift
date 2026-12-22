import XCTest
@testable import MediaLogic

/// Which gift wraps are given up on, and which keep waiting (#1744).
final class GiftWrapOpenFailureTests: XCTestCase {
    private let me = String(repeating: "a1", count: 32)
    private let other = String(repeating: "b2", count: 32)

    /// #1744: with the key in the app, a wrap it can't decrypt will never
    /// open. It used to wait for a signer that isn't there.
    func testOwnKeyCannotDecryptIsUnreadable() {
        XCTAssertTrue(GiftWrapOpenFailure.localDecryptFailed(keyPubkey: me).isUnreadable(account: me))
        XCTAssertTrue(GiftWrapOpenFailure.localDecryptFailed(keyPubkey: me.uppercased()).isUnreadable(account: me))
    }

    func testNotAMessageIsUnreadable() {
        XCTAssertTrue(GiftWrapOpenFailure.notAMessage.isUnreadable(account: me))
    }

    /// Mid account switch the key can already be the next account's.
    func testAnotherAccountsKeyKeepsTheMessage() {
        XCTAssertFalse(GiftWrapOpenFailure.localDecryptFailed(keyPubkey: other).isUnreadable(account: me))
    }

    func testMissingOrInvalidKeyKeepsTheMessage() {
        XCTAssertFalse(GiftWrapOpenFailure.localDecryptFailed(keyPubkey: nil).isUnreadable(account: me))
        XCTAssertFalse(GiftWrapOpenFailure.localDecryptFailed(keyPubkey: "").isUnreadable(account: ""))
    }

    /// Locked key, or a remote signer offline, timed out or refused.
    func testNotTriedKeepsTheMessage() {
        XCTAssertFalse(GiftWrapOpenFailure.notTried.isUnreadable(account: me))
    }
}
