import Foundation
import XCTest
@testable import MediaLogic

/// Delete Account cut off by a kill at every write it makes, then the next
/// launch. The device here is real files plus a keychain dictionary, driven
/// through the same config changes, note, copies and order as
/// `ConfigService.removeAccount` and `finishRemovalsAtLaunch`.
final class AccountRemovalKillTests: XCTestCase {
    static let owner = "npub1owner", gone = "npub1gone", other = "npub1other"
    static let goneHex = String(repeating: "a", count: 64), otherHex = String(repeating: "b", count: 64)

    private final class Device {
        let folder: URL
        var keychain: [String: String] = [:]
        /// Writes and deletes left before the app is killed.
        var left = Int.max
        private(set) var used = 0
        var config = HavenConfig.default
        var notes = AccountRemovalNotes()
        var afterEachStep: () throws -> Void = {}

        var store: ConfigFileStore { ConfigFileStore(url: folder.appendingPathComponent("config.json")) }
        var list: URL { folder.appendingPathComponent("whitelisted_npubs.json") }
        init(_ folder: URL) { self.folder = folder }

        struct Killed: Error {}
        func step(_ work: () throws -> Void) throws {
            guard used < left else { throw Killed() }
            used += 1
            try work()
            try afterEachStep()
        }

        func save() throws {
            try step { notes.cancel(for: config) }
            try step { try store.write(JSONEncoder().encode(config)) }
            try step { try PrivateFile.write(JSONEncoder().encode(config.whitelistedNpubs), to: list) }
        }

        func remove(_ npub: String) throws {
            try step { notes.add(npub) }
            let secrets = config.ownSecrets(of: npub)
            // As removeAccount: the list first, the key only some saves later.
            config.whitelistedNpubs.removeAll { $0 == npub }
            try save()
            if let signer = config.accountBunkerConfigs.removeValue(forKey: npub) { config.clearGlobalBunkerLink(ifHolds: signer) }
            try save()
            if config.activeAccountNpub == npub { config.activeAccountNpub = "" }
            try save()
            config.dropAccount(npub: npub)
            try save()
            try finish(npub, secrets)
        }

        func finish(_ npub: String, _ secrets: [String]) throws {
            var killed: Error?
            func run(_ work: () throws -> Void) { if killed == nil { do { try step(work) } catch { killed = error } } }
            AccountRemovalFinish(
                isSaved: { [self] in
                    guard let data = try? Data(contentsOf: store.url),
                          let saved = try? JSONDecoder().decode(HavenConfig.self, from: data) else { return false }
                    return !saved.holdsAccount(npub)
                },
                cleanCopies: { [self] in
                    var done = false
                    run {
                        done = store.cleanCopies(HavenConfig.self, secrets: secrets, replacingWith: HavenConfig.emptyJSONString,
                                                 needles: HavenConfig.scrubNeedles) {
                            let own = $0.ownSecrets(of: npub)
                            $0.dropAccount(npub: npub)
                            return own
                        }
                    }
                    return done
                },
                deleteSecrets: { [self] in
                    run { keychain["password-\(npub)"] = nil }
                    run { keychain[HavenConfig.nip46ClientSecretAccount(forNpub: npub)] = nil }
                    return true
                },
                deleteFiles: { [self] in
                    run { DMAccountFiles.delete(in: folder, of: [AccountRemovalKillTests.goneHex]) }
                    run { AccountWebLeftovers.delete(in: folder) { $0 == AccountRemovalKillTests.goneHex } }
                },
                clearNote: { [self] in run { notes.remove(npub) } }
            ).run()
            if let killed { throw killed }
        }

        func launch() throws {
            left = .max
            guard case .loaded(let loaded, _) = store.load(HavenConfig.self, hasKey: \.hasKeyMaterial) else { return XCTFail("no config") }
            config = loaded
            if let data = try? Data(contentsOf: list), let saved = try? JSONDecoder().decode([String].self, from: data) {
                config.whitelistedNpubs = HavenConfig.accountList(saved: config.whitelistedNpubs, whitelistFile: saved)
            }
            notes = AccountRemovalNotes(folder: folder)
            var unfinished: [(String, [String])] = []
            for npub in notes.npubs {
                guard npub != config.ownerNpub else { notes.remove(npub); continue }
                unfinished.append((npub, config.ownSecrets(of: npub)))
                config.dropAccount(npub: npub)
            }
            try save()
            for (npub, secrets) in unfinished { try finish(npub, secrets) }
        }
    }

    private func device() throws -> Device {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let device = Device(folder)
        var config = HavenConfig.default
        config.hasCompletedSetup = true
        config.ownerNpub = Self.owner
        config.ownerNcryptsec = "ncryptsec1owner"
        config.whitelistedNpubs = [Self.gone, Self.other]
        config.activeAccountNpub = Self.gone
        config.accountCredentials = [Self.gone: "ncryptsec1gone", Self.other: "ncryptsec1other"]
        config.accountBunkerConfigs[Self.gone] = AccountBunkerConfig(
            bunkerURI: "bunker://signer", signerPubkey: "signer", relayURL: "wss://r", secret: "gonesecret",
            clientSecretKey: "goneclient", clientPubkey: "gonepub")
        device.config = config
        device.notes = AccountRemovalNotes(folder: folder)
        device.keychain = ["owner-key-password": "o", "password-\(Self.gone)": "g", "password-\(Self.other)": "x",
                           HavenConfig.nip46ClientSecretAccount(forNpub: Self.gone): "goneclient"]
        try device.save()
        try Data(contentsOf: device.store.url).write(to: device.store.backupURL)
        for hex in [Self.goneHex, Self.otherHex] {
            for name in ["dm_cache_\(hex.prefix(16)).json", "dm_refused_\(hex.prefix(16)).json", "wot_cache_\(hex).json", "wot_links_\(hex).json"] {
                try Data("[]".utf8).write(to: folder.appendingPathComponent(name))
            }
        }
        return device
    }

    /// Contents already found whole: decoding is the slow part.
    private var whole = Set<Data>()

    /// The main and the other account's keys, in config.json and config.json.bak.
    private func assertOthersWhole(_ device: Device, _ when: String) throws {
        for url in [device.store.url, device.store.backupURL] {
            let data = try Data(contentsOf: url)
            guard !whole.contains(data) else { continue }
            let saved = try JSONDecoder().decode(HavenConfig.self, from: data)
            defer { if saved.accountCredentials[Self.other] != nil, !saved.ownerNcryptsec.isEmpty { whole.insert(data) } }
            XCTAssertEqual(saved.ownerNpub, Self.owner, "\(url.lastPathComponent) \(when)")
            XCTAssertEqual(saved.ownerNcryptsec, "ncryptsec1owner", "\(url.lastPathComponent) \(when)")
            XCTAssertEqual(saved.accountCredentials[Self.other], "ncryptsec1other", "\(url.lastPathComponent) \(when)")
            XCTAssertTrue(saved.whitelistedNpubs.contains(Self.other), "\(url.lastPathComponent) \(when)")
        }
        XCTAssertEqual(device.keychain["owner-key-password"], "o", when)
        XCTAssertEqual(device.keychain["password-\(Self.other)"], "x", when)
    }

    private func assertGone(_ device: Device, _ when: String) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: device.folder.path)
        for name in names where name.hasPrefix("config.json") || name == "whitelisted_npubs.json" {
            let text = try String(contentsOf: device.folder.appendingPathComponent(name), encoding: .utf8)
            for word in [Self.gone, "ncryptsec1gone", "goneclient", "gonesecret"] {
                XCTAssertFalse(text.contains(word), "\(word) in \(name) \(when)")
            }
        }
        XCTAssertEqual(names.filter { $0.contains(Self.goneHex.prefix(16)) }, [], when)
        XCTAssertEqual(names.filter { $0.contains(Self.otherHex.prefix(16)) }.count, 4, when)
        XCTAssertFalse(names.contains(AccountRemovalNotes.fileName), when)
        XCTAssertEqual(Set(device.keychain.keys), ["owner-key-password", "password-\(Self.other)"], when)
    }

    private func stepsOfAWholeRemoval() throws -> Int {
        let device = try device(), before = device.used
        try device.remove(Self.gone)
        try assertGone(device, "not killed")
        try assertOthersWhole(device, "not killed")
        return device.used - before
    }

    func testKilledAtEveryStepTheNextLaunchFinishes() throws {
        let steps = try stepsOfAWholeRemoval()
        XCTAssertGreaterThan(steps, 15)
        for kill in 0..<steps {
            let device = try device()
            device.left = device.used + kill
            device.afterEachStep = { try self.assertOthersWhole(device, "killed at \(kill)") }
            XCTAssertThrowsError(try device.remove(Self.gone))
            // Killed before the note: nothing had happened yet, so nothing is deleted.
            let began = FileManager.default.fileExists(atPath: device.folder.appendingPathComponent(AccountRemovalNotes.fileName).path)
            XCTAssertEqual(began, kill > 0)
            try device.launch()
            if began {
                try assertGone(device, "killed at \(kill)")
            } else {
                XCTAssertEqual(device.config.accountCredentials[Self.gone], "ncryptsec1gone")
            }
        }
    }

    /// The launch that finishes is killed too, at each of its steps.
    func testTheFinishingLaunchCanBeKilledToo() throws {
        for kill in 0..<9 {
            let device = try device()
            device.left = device.used + 3
            XCTAssertThrowsError(try device.remove(Self.gone))
            device.left = .max
            while device.used < 100 { try device.step {} }
            device.afterEachStep = {
                try self.assertOthersWhole(device, "launch killed at \(kill)")
                if device.used >= 101 + kill { throw Device.Killed() }
            }
            if (try? device.launch()) != nil { XCTFail("not killed at \(kill)") }
            device.afterEachStep = {}
            try device.launch()
            try assertGone(device, "launch killed at \(kill)")
        }
    }

    func testAnOldNoteDoesNotDeleteTheAccountAddedAgain() throws {
        for kill in 0...3 {
            let device = try device()
            device.notes.add(Self.gone)
            // Not on the device any more; now it is added.
            device.config.dropAccount(npub: Self.gone)
            device.config.accountCredentials[Self.gone] = "ncryptsec1again"
            device.config.whitelistedNpubs.append(Self.gone)
            device.left = device.used + kill
            XCTAssertEqual((try? device.save()) != nil, kill == 3)
            // Until the note is gone the config on disk is still the old one.
            guard kill > 0 else { continue }
            try device.launch()
            XCTAssertTrue(device.config.whitelistedNpubs.contains(Self.gone), "\(kill)")
            if kill > 1 { XCTAssertEqual(device.config.accountCredentials[Self.gone], "ncryptsec1again") }
        }
    }

    func testANoteNamingTheMainAccountIsDropped() throws {
        let device = try device()
        device.notes.add(Self.owner)
        try device.launch()
        try assertOthersWhole(device, "owner noted")
        XCTAssertEqual(device.notes.npubs, [])
    }

    /// The main account signs with the same signer link as the deleted one.
    func testASecretAnotherAccountUsesStays() throws {
        let device = try device()
        device.config.accountBunkerConfigs[Self.owner] = device.config.accountBunkerConfigs[Self.gone]
        XCTAssertEqual(device.config.ownSecrets(of: Self.gone), ["ncryptsec1gone"])
        try device.save()
        try Data(contentsOf: device.store.url).write(to: device.store.backupURL)
        try device.remove(Self.gone)
        for url in [device.store.url, device.store.backupURL] {
            let saved = try JSONDecoder().decode(HavenConfig.self, from: Data(contentsOf: url))
            XCTAssertEqual(saved.accountBunkerConfigs[Self.owner]?.clientSecretKey, "goneclient")
        }
    }

    /// The main account has no key here: the deleted one's was the only key.
    func testTheOnlyKeyOnTheDeviceGoesFromTheBackupToo() throws {
        let device = try device()
        device.config.ownerNcryptsec = ""
        device.config.accountCredentials[Self.other] = nil
        try device.save()
        try Data(contentsOf: device.store.url).write(to: device.store.backupURL)
        try device.remove(Self.gone)
        try assertGone(device, "only key")
        let backup = try JSONDecoder().decode(HavenConfig.self, from: Data(contentsOf: device.store.backupURL))
        XCTAssertEqual(backup.ownerNpub, Self.owner)
    }

    /// A copy that won't decode loses the deleted key as text, nobody else's.
    func testADamagedCopyKeepsTheOtherKeys() throws {
        let device = try device()
        let copy = device.folder.appendingPathComponent("config.json.unreadable-1700000000")
        try (try Data(contentsOf: device.store.url) + Data("}}".utf8)).write(to: copy)
        try device.remove(Self.gone)
        let text = try String(contentsOf: copy, encoding: .utf8)
        XCTAssertFalse(text.contains("ncryptsec1gone"))
        XCTAssertTrue(text.contains("ncryptsec1owner"))
        XCTAssertTrue(text.contains("ncryptsec1other"))
    }

    /// A signer link whose secret is a word config.json uses itself.
    func testASecretThatIsAFieldNameLeavesTheBackupWhole() throws {
        for word in ["secret", "bunkerURI", "nip46Secret", "ownerNcryptsec"] {
            let device = try device()
            device.config.accountBunkerConfigs[Self.gone]?.secret = word
            device.config.accountBunkerConfigs[Self.other] = AccountBunkerConfig(
                bunkerURI: "bunker://o", signerPubkey: "o", relayURL: "wss://r", secret: "othersecret",
                clientSecretKey: "otherclient", clientPubkey: "otherpub")
            try device.save()
            try Data(contentsOf: device.store.url).write(to: device.store.backupURL)
            try device.remove(Self.gone)
            try assertOthersWhole(device, word)
            try assertGone(device, word)
            let backup = try JSONDecoder().decode(HavenConfig.self, from: Data(contentsOf: device.store.backupURL))
            XCTAssertEqual(backup.accountBunkerConfigs[Self.other]?.secret, "othersecret", word)
        }
    }

    /// Set up again and an account deleted without a restart in between.
    func testNotesWorkAfterAFactoryReset() throws {
        let device = try device()
        device.notes.add(Self.other)
        device.notes.removeAll()
        XCTAssertEqual(AccountRemovalNotes(folder: device.folder).npubs, [])
        device.notes.add(Self.gone)
        XCTAssertEqual(AccountRemovalNotes(folder: device.folder).npubs, [Self.gone])
        let reset = try AppSource.part(of: "Services/ConfigService+FinishRemoval.swift", from: "func forgetMessagesForReset()", to: "DMService.shared")
        XCTAssertTrue(reset.contains("AccountRemovals(notes: notes)"))
    }

    func testARefusedKeychainKeepsTheNote() {
        var cleared = false
        AccountRemovalFinish(isSaved: { true }, cleanCopies: { true }, deleteSecrets: { false }, deleteFiles: {}, clearNote: { cleared = true }).run()
        XCTAssertFalse(cleared)
        var touched = false
        AccountRemovalFinish(isSaved: { false }, cleanCopies: { touched = true; return true }, deleteSecrets: { touched = true; return true },
                             deleteFiles: { touched = true }, clearNote: { touched = true }).run()
        XCTAssertFalse(touched, "the save failed: the next launch does it all")
    }

    func testOnlyWholeAccountWebFilesAreFound() {
        let hex = Self.goneHex
        XCTAssertEqual(AccountWebLeftovers.account(file: "wot_cache_\(hex).json"), hex)
        XCTAssertEqual(AccountWebLeftovers.account(file: "wot_links_\(hex).json.tmp"), hex)
        for name in ["wot_cache.json", "wot_links.json", "wot_cache_abc.json", "wot_cache_\(hex)0.json", "\(hex).json"] {
            XCTAssertNil(AccountWebLeftovers.account(file: name))
        }
    }

    /// The order in ConfigService: note first; both launch steps around the first save.
    func testTheServiceKeepsTheOrder() throws {
        let remove = try AppSource.part(of: "Services/ConfigService+RemoveAccount.swift", from: "func removeAccount(", to: "syncBlacklistToRelay")
        let note = try XCTUnwrap(remove.range(of: "removals.notes.add(npub)"))
        XCTAssertLessThan(note.lowerBound, try XCTUnwrap(remove.range(of: "config.whitelistedNpubs.removeAll")).lowerBound)
        let start = try AppSource.part(of: "Services/ConfigService.swift", from: "    init() {", to: "func reload()")
        let order = ["loadRelayLists()", "prepareRemovalsAtLaunch()", "            save()", "finishRemovalsAtLaunch()"]
            .compactMap { start.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.count, 4)
        XCTAssertEqual(order, order.sorted())
        let reset = try AppSource.part(of: "Services/ConfigService.swift", from: "func resetApp()", to: "removeAll()")
        XCTAssertTrue(reset.contains("forgetMessagesForReset()"), "while the accounts are still known")
    }
}
