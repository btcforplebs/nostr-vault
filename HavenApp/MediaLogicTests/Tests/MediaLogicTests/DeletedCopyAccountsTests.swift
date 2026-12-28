import XCTest
@testable import MediaLogic

/// A deleted account isn't offered again after a restart, and a Factory Reset
/// leaves no account's public key in the settings of the ask.
final class DeletedCopyAccountsTests: XCTestCase {
    private let owner = "npub1fsgzj6t7udv8zhf6zj32mkqhcjcpv52yph5qsdcl0qt94jgdckqs4yjc3w"
    private let gone = "npub13evkv42fprxqfpqdp966kn2cwpjrk9jflp08yelkkue20g977wpsv6pcap"
    private let third = "npub1ks0t9yldwmqlr2k8jnm25gs92za45mp5rhwtkk0r0wlz9wg688zs99ny60"
    private let suite = "deleted-copy-accounts-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suite)!
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent(CopyAccounts.fileName) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func hex(_ npub: String) -> String { MeshPairing.npubHex(npub) ?? "" }

    private func write(_ accounts: [CopyAccounts.Account]) throws {
        try XCTUnwrap(CopyAccounts.fileData(accounts, updatedAt: 1)).write(to: file)
    }

    private func saved() throws -> [CopyAccounts.Account] { try CopyAccounts.check(Data(contentsOf: file)).get() }

    /// As a launch asks, with the settings Delete Account left.
    private func offered(own: [String]) throws -> [String] {
        CopyAccounts.offered(file: try saved(), ownHex: Set(own.map(hex)),
                             settledHex: Set(defaults.stringArray(forKey: DeletedCopyAccounts.settledKey) ?? []),
                             isDeleted: { DeletedCopyAccounts.isDeleted($0, defaults: defaults) }).map(\.npub)
    }

    /// Delete Account's sweep of the settings, then this.
    private func delete(_ npub: String) throws {
        let key = DeletedCopyAccounts.settledKey
        if let kept = AccountDataSweep.scrubbed(defaults.stringArray(forKey: key) ?? [], hex: hex(npub), npub: npub) {
            defaults.set(kept, forKey: key)
        }
        DeletedCopyAccounts.forget(hex: hex(npub), folder: folder, defaults: defaults)
    }

    func testADeletedAccountIsNotOfferedAfterARestart() throws {
        try write([.init(npub: owner, name: "Owner"), .init(npub: gone, name: "Gone"), .init(npub: third, name: "Third")])
        defaults.set([hex(owner), hex(gone)].sorted(), forKey: DeletedCopyAccounts.settledKey)
        try delete(gone)
        XCTAssertEqual(try saved(), [.init(npub: owner, name: "Owner"), .init(npub: third, name: "Third")], "the others as they were")
        XCTAssertEqual(try offered(own: [owner]), [third])
        XCTAssertFalse(DeletedCopyAccounts.isDeleted(hex(owner), defaults: defaults))
    }

    /// Another linked device still has it and sends its list again: it stays
    /// in what that device sent, and isn't asked about here.
    func testALinkedDeviceThatStillHasItDoesNotBringItBack() throws {
        try write([.init(npub: owner), .init(npub: gone)])
        try delete(gone)
        let merged = CopyAccounts.merge(mine: try saved(), theirs: [.init(npub: owner), .init(npub: gone), .init(npub: third)])
        try write(merged)
        XCTAssertEqual(try offered(own: [owner]), [third])
        XCTAssertEqual(CopyAccounts.ownFile(own: [.init(npub: owner)], existing: merged), merged, "their entry is left alone")
    }

    /// The mark is not the key, in any form.
    func testNoPublicKeyStaysInTheSettings() throws {
        defaults.set([hex(gone)], forKey: DeletedCopyAccounts.settledKey)
        try write([.init(npub: owner), .init(npub: gone)])
        try delete(gone)
        let left = "\(try XCTUnwrap(defaults.persistentDomain(forName: suite)))"
        XCTAssertFalse(left.contains(hex(gone)))
        XCTAssertFalse(left.contains(gone))
        XCTAssertTrue(left.contains(DeletedCopyAccounts.mark(hex(gone))))
    }

    func testTheLastOneAndADamagedFileGo() throws {
        try write([.init(npub: gone)])
        try delete(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("{\"npub\":\"\(gone)\"".utf8).write(to: file)
        try delete(gone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try delete(gone)
    }

    /// Nothing of it in the file: not written again.
    func testAFileWithoutItIsLeftAlone() throws {
        try write([.init(npub: owner), .init(npub: third)])
        let before = try Data(contentsOf: file)
        try delete(gone)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testAFactoryResetForgetsEveryAccount() throws {
        defaults.set([hex(owner), hex(third)], forKey: DeletedCopyAccounts.settledKey)
        try delete(gone)
        DeletedCopyAccounts.forgetAll(defaults: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted() ?? [], [])
    }

    // MARK: Where the app uses it

    func testTheAppUsesIt() throws {
        let removal = try AppSource.part(of: "Services/ConfigService+FinishRemoval.swift", from: "deleteFiles: {", to: "clearNote: {")
        let sweep = try XCTUnwrap(removal.range(of: "AppDataWipe.forgetAccount("))
        let forget = try XCTUnwrap(removal.range(of: "DeletedCopyAccounts.forget(hex: hex, folder: self.relayDataDir)"))
        XCTAssertLessThan(sweep.lowerBound, forget.lowerBound)
        let sync = try AppSource.read("Services/Relay/CopyAccountsSync.swift")
        XCTAssertTrue(sync.contains("isDeleted: { DeletedCopyAccounts.isDeleted($0) })"))
        XCTAssertTrue(sync.contains("settledKey = DeletedCopyAccounts.settledKey"))
        XCTAssertTrue(try AppSource.part(of: "Services/Relay/CopyAccountsSync.swift", from: "func forgetForReset()", to: "/// The person's answer")
            .contains("DeletedCopyAccounts.forgetAll()"))
        XCTAssertTrue(try AppSource.read("Services/ResetLeftovers.swift").contains("CopyAccountsSync.shared.forgetForReset()"))
        XCTAssertTrue(try AppSource.part(of: "Services/ConfigService.swift", from: "func resetApp()", to: "func quitApp()").contains("ResetLeftovers.clear()"))
    }
}
