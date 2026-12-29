import XCTest
@testable import MediaLogic

/// Delete Account takes the account's message files along, and the launch
/// clean-up deletes only files of accounts known to be gone.
final class DMAccountFilesTests: XCTestCase {
    private let a = String(repeating: "a1", count: 32)
    private let b = String(repeating: "b2", count: 32)
    private var ka: String { String(a.prefix(16)) }
    private var kb: String { String(b.prefix(16)) }
    private var folder: URL!
    private var vault: URL { folder.appendingPathComponent("haven_database") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dm-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: Names

    func testTheWholeKeySearchMissesTheMessageFiles() {
        XCTAssertFalse(AccountDataSweep.belongs("dm_cache_\(ka).json", hex: a, npub: ""), "why these need their own rule")
        for name in ["dm_cache_\(ka).json", "dm_cache_\(ka).unreadable-1798.json", "dm_unreadable_v2_\(ka).json",
                     "dm_unreadable_\(ka).json", "dm_refused_\(ka).json"] {
            XCTAssertEqual(DMAccountFiles.key(file: name), DMAccountFiles.key(account: a.uppercased()), name)
        }
    }

    func testOtherFilesAreNobodys() {
        for name in ["dm_relay_lists.json", "dm_cache.json", "dm_cache_owner.json", "config.json", "\(a).json",
                     "dm_cache_\(ka)ff.json", "dm_cache_\(ka)", "dm_cache_zzzzzzzzzzzzzzzz.json"] {
            XCTAssertNil(DMAccountFiles.key(file: name), name)
        }
        XCTAssertNil(DMAccountFiles.key(account: "a1"))
        XCTAssertNil(DMAccountFiles.key(account: ""))
    }

    // MARK: Leftovers

    func testLeftoversAreOnlyThoseOfAccountsGone() {
        let names = ["dm_cache_\(ka).json", "dm_cache_\(kb).json", "dm_refused_\(kb).json", "dm_cache_owner.json", "config.json"]
        XCTAssertEqual(DMAccountFiles.leftovers(in: names, accounts: [a]), ["dm_cache_\(kb).json", "dm_refused_\(kb).json"])
        XCTAssertEqual(DMAccountFiles.leftovers(in: names, accounts: [a, b]), [])
    }

    func testAnUnknownEmptyOrDamagedListDeletesNothing() {
        let names = ["dm_cache_\(ka).json", "dm_cache_\(kb).json"]
        for accounts: Set<String>? in [nil, [], [""], [a, "npub-that-did-not-decode"]] {
            XCTAssertEqual(DMAccountFiles.leftovers(in: names, accounts: accounts), [])
        }
    }

    // MARK: The list itself

    private func hexes() -> Set<String>? {
        SavedAccountList.hexes(folder: folder, vaultFolder: vault) { $0.hasPrefix("npub-") ? String(repeating: String($0.suffix(2)), count: 32) : nil }
    }

    private func write(_ config: [String: Any], to name: String = "config.json") throws {
        try JSONSerialization.data(withJSONObject: config).write(to: folder.appendingPathComponent(name))
    }

    private var good: [String: Any] { ["hasCompletedSetup": true, "ownerNpub": "npub-a1", "whitelistedNpubs": ["npub-b2"]] }

    func testAWholeListIsRead() throws {
        try write(good)
        XCTAssertEqual(hexes(), [a, b])
    }

    func testAnAccountOnlyASettingOrTheVaultStillNamesIsOnTheDevice() throws {
        let c = String(repeating: "c3", count: 32), d = String(repeating: "d4", count: 32)
        try write(good.merging(["accountSigningModes": ["npub-c3": "nip46"]]) { $1 })
        try Data("[\"npub-d4\"]".utf8).write(to: vault.appendingPathComponent("whitelisted_npubs.json"))
        XCTAssertEqual(hexes(), [a, b, c, d])
    }

    func testAnythingMissingOrOddMeansNotKnown() throws {
        XCTAssertNil(hexes(), "no file")
        try Data("{\"ownerNpub\": \"npu".utf8).write(to: folder.appendingPathComponent("config.json"))
        XCTAssertNil(hexes(), "cut short")
        for (field, value) in [("whitelistedNpubs", nil), ("whitelistedNpubs", ["npub-b2", "junk"]), ("whitelistedNpubs", "x"),
                               ("ownerNpub", ""), ("ownerNpub", nil), ("hasCompletedSetup", false),
                               ("accountCredentials", [1])] as [(String, Any?)] {
            var config = good
            config[field] = value
            try write(config)
            XCTAssertNil(hexes(), "\(field) \(value ?? "missing")")
        }
    }

    func testADamagedVaultListOrARebuiltConfigMeansNotKnown() throws {
        try write(good)
        let list = vault.appendingPathComponent("whitelisted_npubs.json")
        try Data("[".utf8).write(to: list)
        XCTAssertNil(hexes())
        try FileManager.default.removeItem(at: list)
        XCTAssertNotNil(hexes())
        try write(good, to: "config.json.unreadable-1798")
        XCTAssertNil(hexes())
    }

    // MARK: A write that comes after the delete

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func testAMessageStillBeingOpenedDoesNotWriteTheFilesAgain() throws {
        let writer = DMCacheWriter(delay: 60) { try $0.write(to: $1) }
        let cache = file("dm_cache_\(ka).json"), refused = file("dm_refused_\(ka).json"), other = file("dm_cache_\(kb).json")
        try Data("old".utf8).write(to: cache)
        writer.schedule(cache) { Data("waiting".utf8) }          // saved just before the delete
        writer.schedule(other) { Data("other".utf8) }
        writer.forget([ka]) { try? FileManager.default.removeItem(at: cache) }
        writer.schedule(cache) { Data("late".utf8) }             // opened, or the account switch, after it
        writer.schedule(refused) { Data("late".utf8) }
        writer.flushAndWait()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: refused.path))
        XCTAssertEqual(try Data(contentsOf: other), Data("other".utf8), "the other account's save still lands")
    }

    func testAnAccountAddedAgainIsSavedAgain() throws {
        let writer = DMCacheWriter(delay: 60) { try $0.write(to: $1) }
        writer.forget([ka]) {}
        writer.schedule(file("dm_cache_\(ka).json")) { Data("late".utf8) }
        writer.allow(ka)
        writer.flushAndWait()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("dm_cache_\(ka).json").path), "the old run's save stays out")
        writer.schedule(file("dm_cache_\(ka).json")) { Data("new".utf8) }
        writer.flushAndWait()
        XCTAssertEqual(try Data(contentsOf: file("dm_cache_\(ka).json")), Data("new".utf8))
    }
}
