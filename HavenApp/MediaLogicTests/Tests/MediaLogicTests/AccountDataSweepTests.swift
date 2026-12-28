import XCTest
@testable import MediaLogic

/// Delete Account on one account's page: only that account's files and
/// settings match.
final class AccountDataSweepTests: XCTestCase {
    private let hex = String(repeating: "ab", count: 32)
    private let npub = "npub1" + String(repeating: "x", count: 58)
    private let otherHex = String(repeating: "cd", count: 32)

    func testNamesHoldingTheHexOrNpubMatch() {
        XCTAssertTrue(AccountDataSweep.belongs("\(hex).json", hex: hex, npub: npub))
        XCTAssertTrue(AccountDataSweep.belongs("followersSeenAt.\(hex.uppercased())", hex: hex, npub: npub))
        XCTAssertTrue(AccountDataSweep.belongs("deleted_notes_\(npub).json", hex: hex, npub: npub))
        XCTAssertTrue(AccountDataSweep.belongs("composer_drafts_\(npub.uppercased()).json", hex: hex, npub: npub))
    }

    func testOtherAccountsAndSharedFilesDoNotMatch() {
        XCTAssertFalse(AccountDataSweep.belongs("\(otherHex).json", hex: hex, npub: npub))
        XCTAssertFalse(AccountDataSweep.belongs("deleted_notes_owner.json", hex: hex, npub: npub))
        XCTAssertFalse(AccountDataSweep.belongs("config.json", hex: hex, npub: npub))
        XCTAssertFalse(AccountDataSweep.belongs("profiles_cache.json", hex: hex, npub: npub))
    }

    func testMalformedKeysMatchNothing() {
        XCTAssertFalse(AccountDataSweep.belongs("anything.json", hex: "", npub: ""))
        XCTAssertFalse(AccountDataSweep.belongs("ab.json", hex: "ab", npub: "npub1"))
        XCTAssertFalse(AccountDataSweep.belongs("npub1x.json", hex: "zz", npub: "npub1x"))
        let notHex = String(repeating: "zz", count: 32)
        XCTAssertFalse(AccountDataSweep.belongs("\(notHex).json", hex: notHex, npub: ""))
    }

    func testTheVaultAndConfigAreNeverWalked() {
        XCTAssertTrue(AccountDataSweep.skipped.contains("haven_database"))
        XCTAssertTrue(AccountDataSweep.skipped.contains("config.json"))
    }

    func testSharedListsLoseOnlyThisAccount() throws {
        let list = try XCTUnwrap(AccountDataSweep.scrubbed([otherHex, hex, npub], hex: hex, npub: npub) as? [String])
        XCTAssertEqual(list, [otherHex])
        let dict = try XCTUnwrap(AccountDataSweep.scrubbed([hex: 1, otherHex: 2], hex: hex, npub: npub) as? [String: Int])
        XCTAssertEqual(dict, [otherHex: 2])
    }

    func testUntouchedSettingsAreLeftAlone() {
        XCTAssertNil(AccountDataSweep.scrubbed([otherHex], hex: hex, npub: npub))
        XCTAssertNil(AccountDataSweep.scrubbed([otherHex: 1], hex: hex, npub: npub))
        XCTAssertNil(AccountDataSweep.scrubbed(42, hex: hex, npub: npub))
        XCTAssertNil(AccountDataSweep.scrubbed(hex, hex: hex, npub: npub))
    }

    // MARK: Factory Reset

    /// Only the main account's settings went; a second account's key stayed in their names.
    func testAFactoryResetClearsEveryAccountsSettings() throws {
        let suite = "account-sweep-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for account in [hex, otherHex] {
            for name in ["groups.list.v1.\(account)", "followersSeenAt.\(account.uppercased())", "dm.sentCopyBackfill.v3.\(account)"] {
                defaults.set(1, forKey: name)
            }
        }
        defaults.set(true, forKey: "useDarkMode")
        AccountDataSweep.removeSettings(namedAfter: [], from: defaults)
        AccountDataSweep.removeSettings(namedAfter: ["", "ab"], from: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.count, 7, "no key, nothing removed")
        AccountDataSweep.removeSettings(namedAfter: [hex, otherHex], from: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), ["useDarkMode"])
    }

    /// The accounts are read before the config is reset. Leave Nostr's second pass keeps to the main account.
    func testTheResetReadsTheAccountsFirst() throws {
        let reset = try AppSource.part(of: "Services/ConfigService.swift", from: "func resetApp()", to: "func quitApp()")
        let order = ["let accounts = allAccountHexes", "forgetMessagesForReset()", "forgetting: accounts)", "config = HavenConfig.default"]
            .compactMap { reset.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.count, 4)
        XCTAssertEqual(order, order.sorted())
        XCTAssertTrue(try AppSource.read("Services/AppDataWipe.swift")
            .contains("AccountDataSweep.removeSettings(namedAfter: hexes, from: .standard)"))
        XCTAssertTrue(try AppSource.read("Services/LeaveNostrService.swift").contains("forgetting: ownerHex)"))
    }
}
