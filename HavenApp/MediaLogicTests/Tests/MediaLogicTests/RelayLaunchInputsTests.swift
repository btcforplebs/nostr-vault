import XCTest
@testable import MediaLogic

/// Saving Settings restarts the relay exactly when `LaunchInputs` differ, so
/// this table is the whole safety property of the auto-restart: app-side
/// settings must never bounce the relay, and anything the relay reads at
/// start must.
final class RelayLaunchInputsTests: XCTestCase {
    private let dir = URL(fileURLWithPath: "/tmp/relay-launch-inputs")

    private func base() -> HavenConfig {
        var config = HavenConfig.default
        config.ownerNpub = "npub1owner"
        return config
    }

    private func restarts(from start: HavenConfig? = nil, _ change: (inout HavenConfig) -> Void) -> Bool {
        let before = start ?? base()
        var after = before
        change(&after)
        XCTAssertNotEqual(before, after, "the change under test must change the config")
        return RelayConfiguration.launchInputs(config: before, relayDataDir: dir)
            != RelayConfiguration.launchInputs(config: after, relayDataDir: dir)
    }

    func testAppSideSettingsDoNotRestart() {
        XCTAssertFalse(restarts { $0.themeColor = $0.themeColor + "-other" })
        XCTAssertFalse(restarts { $0.textSizeScale = 1.3 })
        XCTAssertFalse(restarts { $0.activeAccountNpub = "npub1other" })
        // Reaches a running relay live through UpdateBlacklistC.
        XCTAssertFalse(restarts { $0.blacklistedNpubs = ["npub1blocked"] })
    }

    func testRelayFacingSettingsRestart() {
        // The vault reads the owner's read relays now (VaultSeedRelays), so a
        // new read list reaches it on restart.
        XCTAssertTrue(restarts { $0.feedRelays = ["wss://feed.example"] })
        XCTAssertTrue(restarts { $0.logLevel = "DEBUG" })
        XCTAssertTrue(restarts { $0.relayPort = 4455 })
        XCTAssertTrue(restarts { $0.relayURL = "relay.example.com" })
        XCTAssertTrue(restarts { $0.outboxMaxEventsPerMinute += 10 })
    }

    /// The list files are written beside the relay at start, outside the env
    /// dictionary, so a new env key is covered automatically but these are not.
    func testRelayListFilesRestart() {
        XCTAssertTrue(restarts { $0.dmRelays = ["wss://dm.example"] })
        // The whitelist file holds every account (vaultWhitelistNpubs),
        // watch-only included: adding one by npub reaches the relay.
        XCTAssertTrue(restarts { $0.whitelistedNpubs = ["npub1friend"] })
        // A key or signer added to an account already there makes it a
        // private reader (vaultPrivateReaderNpubs): that reaches the relay too.
        var keyed = base()
        keyed.whitelistedNpubs = ["npub1friend"]
        XCTAssertTrue(restarts(from: keyed) { $0.accountCredentials["npub1friend"] = "ncryptsec1placeholder" })
        XCTAssertTrue(restarts { $0.importSeedRelays = ["wss://seed.example"] })
        XCTAssertTrue(restarts { $0.blastrRelays = ["wss://blast.example"] })
    }

    func testUnchangedConfigDoesNotRestart() {
        XCTAssertEqual(
            RelayConfiguration.launchInputs(config: base(), relayDataDir: dir),
            RelayConfiguration.launchInputs(config: base(), relayDataDir: dir)
        )
    }
}

/// A Relays Save that only changes the relay lists (seed, broadcast, DM)
/// reaches the running relay live (ReloadRelayListsC); anything else still
/// restarts it.
final class RelayListsLiveChangeTests: XCTestCase {
    private let dir = URL(fileURLWithPath: "/tmp/relay-launch-inputs")

    private func live(_ edit: (inout HavenConfig) -> Void) -> Bool {
        var before = HavenConfig.default
        before.ownerNpub = "npub1owner"
        var after = before
        edit(&after)
        return RelayConfiguration.onlyListsDiffer(
            from: RelayConfiguration.launchInputs(config: before, relayDataDir: dir),
            to: RelayConfiguration.launchInputs(config: after, relayDataDir: dir))
    }

    func testWriteOffOnAReadRelayIsLive() {
        XCTAssertTrue(live { $0.blastrRelays = Array($0.blastrRelays.dropLast()) })
    }

    /// A new write-only relay is also a new vault seed: both lists reload.
    func testANewWriteOnlyRelayIsLive() {
        XCTAssertTrue(live { $0.blastrRelays = ["wss://write.example"] })
    }

    func testReadAndDMChangesAreLive() {
        XCTAssertTrue(live { $0.feedRelays = ["wss://feed.example"] }, "read relays feed the vault's seeds")
        XCTAssertTrue(live { $0.dmRelays = ["wss://dm.example"] })
    }

    func testOtherInputsStillRestart() {
        XCTAssertFalse(live { $0.blastrRelays = ["wss://write.example"]; $0.relayPort = 4455 }, "a port change rides along")
        XCTAssertFalse(live { $0.relayPort = 4455 })
    }

    func testNothingChangedForTheRelayIsNotAReload() {
        XCTAssertFalse(live { $0.themeColor = $0.themeColor + "-other" })
    }

    /// The reload reads the files, so all three are written as a start writes them.
    func testReloadWritesAllThreeListFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("relay-lists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var config = HavenConfig.default
        config.ownerNpub = "npub1owner"
        config.dmRelays = ["wss://dm.example"]
        let inputs = RelayConfiguration.launchInputs(config: config, relayDataDir: root)
        try RelayConfiguration.writeReloadableListFiles(config: config, inputs: inputs, under: root)
        func read(_ name: String) throws -> [String] {
            try JSONDecoder().decode([String].self, from: Data(contentsOf: root.appendingPathComponent(name)))
        }
        XCTAssertEqual(try read(config.blastrRelaysFile), inputs.blastrRelays)
        XCTAssertEqual(try read(RelayConfiguration.dmRelaysFile), ["wss://dm.example"])
        XCTAssertEqual(try read(config.importSeedRelaysFile), RelayCheck.importSeeds(fixed: inputs.importSeedRelays, own: []))

        // Setup's first import leaves out what was switched off in the relay check.
        let off = try XCTUnwrap(inputs.importSeedRelays.first)
        try RelayConfiguration.writeReloadableListFiles(config: config, inputs: inputs, under: root, skipping: [off])
        XCTAssertEqual(try read(config.importSeedRelaysFile), Array(inputs.importSeedRelays.dropFirst()))
    }
}
