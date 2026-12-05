import XCTest
@testable import MediaLogic

/// The built-in wallet syncs with the Vault for the accounts the engine lets
/// read `/private` and that can sign here. Before F4-FIX the syncer used
/// `vaultPrivateReaderNpubs`, which leaves the owner out (the engine adds it
/// itself), so the device owner's wallet never synced.
final class CashuVaultAccessTests: XCTestCase {
    private let owner = "npub1fsgzj6t7udv8zhf6zj32mkqhcjcpv52yph5qsdcl0qt94jgdckqs4yjc3w"
    private let keyed = "npub13evkv42fprxqfpqdp966kn2cwpjrk9jflp08yelkkue20g977wpsv6pcap"
    private let watched = "npub1d3lkmjhu0mml5fy8tny0sqc55ggm9jsevx40pvurwlstvx9a7hpspnlmth"

    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("HavenApp")

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.app.appendingPathComponent(path), encoding: .utf8)
    }

    private func config() -> HavenConfig {
        var c = HavenConfig()
        c.ownerNpub = owner
        c.whitelistedNpubs = [owner, keyed, watched]
        c.accountCredentials[keyed] = "ncryptsec1placeholder"
        return c
    }

    func testOwnerThatCanSignSyncs() {
        XCTAssertEqual(config().cashuVaultNpubs(ownerCanSign: true), [owner, keyed])
    }

    func testWatchOnlyOwnerAndWatchOnlyAccountsDoNot() {
        XCTAssertEqual(config().cashuVaultNpubs(ownerCanSign: false), [keyed])
        var c = config()
        c.ownerNpub = ""
        c.whitelistedNpubs = [keyed, watched]
        XCTAssertEqual(c.cashuVaultNpubs(ownerCanSign: true), [keyed], "no owner set yet")
    }

    /// The syncer asks this list, and iOS starts the syncer at launch.
    func testSyncerUsesItAndIOSStartsIt() throws {
        let syncer = try source("Services/Cashu/CashuVaultSyncer.swift")
        XCTAssertTrue(syncer.contains("config.cashuVaultNpubs(ownerCanSign:"))
        XCTAssertFalse(syncer.contains("vaultPrivateReaderNpubs.first"))
        let appDelegate = try String(contentsOf: Self.app.deletingLastPathComponent()
            .appendingPathComponent("HavenApp-iOS/AppDelegate.swift"), encoding: .utf8)
        XCTAssertTrue(appDelegate.contains("CashuVaultSyncer.start()"))
    }

    func testRestoreRetryBacksOffThenStops() {
        XCTAssertNil(CashuRestoreRetry.delay(attempt: 0))
        XCTAssertEqual((1...CashuRestoreRetry.maxAttempts).compactMap { CashuRestoreRetry.delay(attempt: $0) },
                       [5, 10, 20, 40, 60, 60, 60, 60])
        XCTAssertNil(CashuRestoreRetry.delay(attempt: CashuRestoreRetry.maxAttempts + 1))
    }

    /// Only "the Vault didn't answer" retries on a timer; the syncer reads
    /// the outcome before it decides.
    func testOnlyUnreachableRetries() throws {
        let syncer = try source("Services/Cashu/CashuVaultSyncer.swift")
        XCTAssertTrue(syncer.contains("guard outcome == .cantReachVault else"))
        XCTAssertTrue(syncer.contains("retryIfUnreachable(me, outcome)"))
    }
}
