import XCTest
@testable import MediaLogic

/// Setup's second question (Logen 2026-11-05): "New to Nostr Vault?" Yes is
/// the relay import; No copies from the other vault. No backup zip in setup,
/// and no "Who showed you this app?" for people who already use Nostr.
final class NewToVaultQuestionTests: XCTestCase {
    private let q = NewToVaultQuestion.step

    /// The Mac asks what the iPhone asks; only its done screen is extra.
    func testAskedRightAfterTheKey() {
        XCTAssertEqual(NewToVaultQuestion.steps(isIOS: true), [12, q, 14, 13])
        XCTAssertEqual(NewToVaultQuestion.steps(isIOS: false), [12, q, 14, 13, 8])
        XCTAssertEqual(NewToVaultQuestion.previous, 12)
        XCTAssertEqual(NewToVaultQuestion.relayImportStep, 14)
    }

    /// "Who showed you this app?" is only for people new to Nostr.
    func testNoReferrerForPeopleWhoUseNostr() {
        for isIOS in [true, false] {
            XCTAssertFalse(NewToVaultQuestion.steps(isIOS: isIOS).contains(15))
        }
    }

    /// Someone else's backup (code 2) is refused with its own message, not
    /// the generic failure, and only 0 counts as restored.
    func testRestoreCodes() {
        XCTAssertNil(BackupRestoreCode.error(code: 0))
        let notOurs = BackupRestoreCode.error(code: 2)
        XCTAssertEqual(notOurs?.contains("isn't this vault's"), true)
        XCTAssertNotEqual(notOurs, BackupRestoreCode.error(code: 1))
        XCTAssertNotNil(BackupRestoreCode.error(code: 1))
    }
}
