import XCTest
@testable import MediaLogic

/// What a signer encrypted is signed and sent only once it opens again to
/// what went in (`ListMerge.sealed`): a blank, cut-off or echoed answer would
/// lose private entries or show them to everyone. Web twin: private-list-seal.test.mjs.
final class SealedBeforeSendTests: XCTestCase {
    private struct Denied: Error {}
    private typealias Crypt = (String, Bool) throws -> String

    /// Stand-in for NIP-44 to self.
    private static let seal: Crypt = { text, _ in "v2:" + Data(text.utf8).base64EncodedString() }
    private static let open: Crypt = { text, _ in
        guard text.hasPrefix("v2:"), let data = Data(base64Encoded: String(text.dropFirst(3))) else { throw Denied() }
        return String(decoding: data, as: UTF8.self)
    }

    private func sealed(_ plain: String, _ encrypt: @escaping Crypt, _ decrypt: @escaping Crypt = open) async -> String? {
        await ListMerge.sealed(plain, nip04: false, decrypt: { try decrypt($0, $1) }, encrypt: { try encrypt($0, $1) })
    }

    func testOnlyAnAnswerThatOpensAgainIsTaken() async throws {
        let plain = #"[["p","aa"],["word","a\/b \"é\""]]"#
        let good = await sealed(plain, Self.seal)
        XCTAssertEqual(try Self.open(XCTUnwrap(good), false), plain)
        let answers: [(String, Crypt, Crypt)] = [
            ("blank", { _, _ in "" }, Self.open), ("spaces", { _, _ in " \n" }, Self.open), ("an error text", { _, _ in "error: denied" }, Self.open),
            ("cut off", { try String(Self.seal($0, $1).prefix(20)) }, Self.open), ("another list", { try Self.seal("[]", $1) }, Self.open),
            ("NIP-04", { try Self.seal($0, $1) + "?iv=AA" }, Self.open), ("an error", { _, _ in throw Denied() }, Self.open),
            ("the text back", { text, _ in text }, Self.open), ("the text back both ways", { text, _ in text }, { text, _ in text }),
            ("doesn't open", Self.seal, { _, _ in throw Denied() }), ("opens blank", Self.seal, { _, _ in "" }),
        ]
        for (what, encrypt, decrypt) in answers {
            let taken = await sealed(plain, encrypt, decrypt)
            XCTAssertNil(taken, what)
        }
    }

    /// List backups › Merge took any answer that wasn't an error.
    func testAMergeChecksItsPrivatePartBeforeSigning() throws {
        let save = try AppSource.part(of: "Services/Nostr/NostrService+ListMerge.swift", from: "func saveMergedList(", to: "signEventAsync(")
        XCTAssertTrue(save.contains("let sealed = await ListMerge.sealed("))
        XCTAssertEqual(save.components(separatedBy: "encryptToSelf(").count - 1, 1, "encrypted only through the check")
        XCTAssertTrue(save.contains("return .refused(\"Your private entries couldn't be encrypted. Nothing was changed.\")"))
    }

    /// A show key backup took any answer without "nsec1" in it, and a Vault
    /// holding that made the show count as safe.
    func testAShowKeyBackupChecksItOpensBeforeSigning() throws {
        let backup = try AppSource.part(of: "Services/Podcast/ShowKeyBackup.swift", from: "static func backup(show: String", to: "signEventAsync(")
        XCTAssertTrue(backup.contains("guard let sealed = await ListMerge.sealed("))
        XCTAssertEqual(backup.components(separatedBy: "encryptToSelf(").count - 1, 1, "encrypted only through the check")
        XCTAssertTrue(backup.contains("!sealed.lowercased().contains(\"nsec1\") else { throw BackupError.encryptFailed }"))
    }
}
