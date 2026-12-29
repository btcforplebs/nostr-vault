import XCTest

/// Removing the active account must leave it through
/// `ConfigService.switchActiveAccount(to: nil)`, not by clearing
/// `activeAccountNpub` directly. Only the switch posts
/// `BlockedAccountsUpdated` and resets the signing mode. The switch has to
/// come after `removeBunkerConfig`: that call already detaches the active
/// signer, and its session drop must land before the owner's connect, which
/// can share the same signer session key.
/// Both remove paths (the list's swipe, DeleteAccountView) call `ConfigService.removeAccount`.
/// Neither file can be built here (SwiftUI, the whole app), so this reads
/// their source.
final class AccountRemovalSwitchTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HavenApp/\(path)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func settingsSource() throws -> String { try source("Views/Settings/AccountsSettingsView.swift") }
    private func removeSource() throws -> String { try source("Services/ConfigService+RemoveAccount.swift") }

    private func finishSource() throws -> String { try source("Services/ConfigService+FinishRemoval.swift") }

    private func offsets(of needle: String, in source: String) -> [Int] {
        var result: [Int] = []
        var searchStart = source.startIndex
        while let r = source.range(of: needle, range: searchStart..<source.endIndex) {
            result.append(source.distance(from: source.startIndex, to: r.lowerBound))
            searchStart = r.upperBound
        }
        return result
    }

    func testRemovalNeverClearsTheActiveAccountDirectly() throws {
        XCTAssertEqual(offsets(of: "activeAccountNpub = \"\"", in: try settingsSource()), [])
        XCTAssertEqual(offsets(of: "activeAccountNpub = \"\"", in: try removeSource()), [])
    }

    /// A swipe in the list opens the Delete Account page, and that page goes
    /// through the one removal, so neither can leave the account's blocks,
    /// settings or cache files behind.
    func testBothRemovePathsUseTheOneRemoval() throws {
        for (file, removals) in [(try settingsSource(), 0), (try source("Views/Settings/DeleteAccountView.swift"), 1)] {
            XCTAssertEqual(offsets(of: "configService.removeAccount(npub:", in: file).count, removals)
            XCTAssertEqual(offsets(of: "removeBunkerConfig(forNpub:", in: file), [])
            XCTAssertEqual(offsets(of: "removeCredential(forNpub:", in: file), [])
        }
    }

    /// The removal also sweeps the account's own cache files and settings.
    func testTheRemovalSweepsTheAccountsFiles() throws {
        let source = try removeSource()
        let save = try XCTUnwrap(offsets(of: "save()", in: source).first)
        let finish = try XCTUnwrap(offsets(of: "finishRemoval(npub, secrets: secrets)", in: source).first)
        XCTAssertGreaterThan(finish, save)
        XCTAssertEqual(offsets(of: "AppDataWipe.forgetAccount(", in: try finishSource()).count, 1)
    }

    /// The removal switches away from the account only after its bunker
    /// config is gone, drops every per-account entry, and tells the relay.
    func testTheRemovalSwitchesAwayAfterDroppingTheSigner() throws {
        let source = try removeSource()
        let removal = try XCTUnwrap(offsets(of: "removeBunkerConfig(forNpub:", in: source).first)
        let switchAway = try XCTUnwrap(offsets(of: "switchActiveAccount(to: nil)", in: source).first)
        XCTAssertGreaterThan(switchAway, removal)
        let entries = try XCTUnwrap(offsets(of: "removeAccountEntries(npub:", in: source).first)
        let sync = try XCTUnwrap(offsets(of: "syncBlacklistToRelay()", in: source).first)
        XCTAssertGreaterThan(sync, entries)
    }
}
