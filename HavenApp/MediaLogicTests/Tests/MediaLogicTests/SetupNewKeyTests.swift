import XCTest
@testable import MediaLogic

/// Settings bug 43: the app dies between "Back up your key" and the lock step,
/// and setup must come back with the key the person backed up. A throwaway key
/// every time; its public key is itself.
@MainActor
final class SetupNewKeyTests: XCTestCase {
    private let keychain = FakeKeychain()
    private var minted = 0

    private func mint() -> SetupNewKey.Pair? {
        minted += 1
        let data = Data((0..<32).map { _ in UInt8.random(in: 1...255) })
        return (Bech32.encode(hrp: "npub", data: data)!, Bech32.encode(hrp: "nsec", data: data)!)
    }

    /// Setup opened: every window and every launch has its own.
    private func open(_ chain: CredentialKeychain? = nil) -> SetupNewKey {
        SetupNewKey(publicKey: { $0 }, keychain: chain ?? keychain, privateGroup: "mine")
    }

    private var kept: String? {
        CredentialStore.get(account: SetupNewKey.account, in: keychain, privateGroup: "mine")
    }

    /// A key shown in a run of setup that then died.
    private func shownThenDied() throws -> SetupNewKey.Pair {
        var run = open()
        return try XCTUnwrap(run.keep(orMake: mint))
    }

    func testAfterARestartTheShownKeyComesBack() throws {
        let shown = try shownThenDied()
        var next = open()
        XCTAssertTrue(try next.hasEarlier())
        try next.carryOn()
        let pair = try XCTUnwrap(next.take(orMake: mint))
        XCTAssertEqual(pair.nsec, shown.nsec)
        XCTAssertEqual(pair.npub, shown.npub)
        XCTAssertEqual(try next.keep(orMake: mint)?.nsec, shown.nsec)
        XCTAssertEqual(minted, 1)
    }

    func testStartingOverRemovesItAndMakesAnother() throws {
        let shown = try shownThenDied()
        var next = open()
        try next.startOver()
        XCTAssertNil(kept)
        let pair = try XCTUnwrap(next.keep(orMake: mint))
        XCTAssertNotEqual(pair.nsec, shown.nsec)
        XCTAssertEqual(kept, pair.nsec)
    }

    /// Made at the front door, kept only when it is about to be shown.
    func testAKeyNobodySawIsNotKept() throws {
        var run = open()
        XCTAssertNotNil(run.take(orMake: mint))
        XCTAssertTrue(keychain.rows.isEmpty)
        XCTAssertFalse(try open().hasEarlier())
    }

    func testItSitsOnlyInThePrivateGroupOnThisDevice() throws {
        _ = try shownThenDied()
        XCTAssertEqual(keychain.rows.map(\.account), [SetupNewKey.account])
        XCTAssertEqual(keychain.rows.map(\.group), ["mine"])
        XCTAssertEqual(keychain.rows.map(\.accessible), [CredentialStore.accessible])
    }

    /// Shown but not kept would be the bug again.
    func testAKeychainThatRefusesShowsNoKey() throws {
        keychain.addStatus = errSecInteractionNotAllowed
        var run = open()
        XCTAssertThrowsError(try run.keep(orMake: mint))
        keychain.addStatus = nil
        XCTAssertEqual(try run.keep(orMake: mint)?.nsec, kept)
        XCTAssertEqual(minted, 1)
    }

    /// A locked keychain is not an empty one: no second key is made.
    func testALockedKeychainMakesNoSecondKey() {
        var run = open(LockedKeychain())
        XCTAssertThrowsError(try run.hasEarlier())
        XCTAssertThrowsError(try run.carryOn())
        XCTAssertThrowsError(try run.startOver())
        XCTAssertThrowsError(try run.keep(orMake: mint))
        XCTAssertEqual(minted, 0)
    }

    /// Two windows, both past the front door before either showed a key.
    func testASecondWindowShowsTheKeyAlreadyShown() throws {
        var first = open(), second = open()
        _ = first.take(orMake: mint)
        _ = second.take(orMake: mint)
        let shown = try XCTUnwrap(first.keep(orMake: mint))
        XCTAssertEqual(try second.keep(orMake: mint)?.nsec, shown.nsec)
        XCTAssertEqual(kept, shown.nsec)
    }

    /// Stale spare (2026-11-22): the same key after a detour through Bring an
    /// account.
    func testTheKeyOutlivesADetour() throws {
        var run = open()
        let shown = try XCTUnwrap(run.keep(orMake: mint))
        XCTAssertFalse(try run.hasEarlier())
        XCTAssertEqual(run.take(orMake: mint)?.nsec, shown.nsec)
        XCTAssertEqual(try run.keep(orMake: mint)?.nsec, shown.nsec)
        XCTAssertEqual(kept, shown.nsec)
        XCTAssertEqual(minted, 1)
    }

    /// The engine failed at the front door: the key step makes it.
    func testAFailedMakeIsTriedAgain() throws {
        var run = open()
        XCTAssertNil(run.take(orMake: { nil }))
        XCTAssertNil(try run.keep(orMake: { nil }))
        XCTAssertEqual(try run.keep(orMake: mint)?.nsec, kept)
        XCTAssertNotNil(kept)
    }

    // MARK: Removed once done

    private func finished() -> HavenConfig {
        var config = HavenConfig.default
        config.ownerNpub = "npub1new"
        config.ownerNcryptsec = "ncryptsec1new"
        config.hasCompletedSetup = true
        return config
    }

    func testDoneOnlyWhenConfigJSONHoldsTheAccount() throws {
        let live = finished()
        XCTAssertTrue(SetupNewKey.isDone(live, onDisk: try JSONEncoder().encode(live)))
        XCTAssertFalse(SetupNewKey.isDone(live, onDisk: nil))
        XCTAssertFalse(SetupNewKey.isDone(live, onDisk: Data("{".utf8)))
        var unfinished = live, otherKey = live, otherAccount = live
        unfinished.hasCompletedSetup = false
        otherKey.ownerNcryptsec = "ncryptsec1old"
        otherAccount.ownerNpub = "npub1old"
        for config in [unfinished, otherKey, otherAccount] {
            XCTAssertFalse(SetupNewKey.isDone(live, onDisk: try JSONEncoder().encode(config)))
        }
    }

    /// A launch that finishes a halfway setup, or loads config.json.bak,
    /// keeps it; the next launch, with the account on disk, removes it.
    func testALaunchRemovesItOnlyOnceTheAccountIsOnDisk() throws {
        let shown = try shownThenDied()
        var config = finished()
        config.hasCompletedSetup = false
        var launch = open()
        launch.forgetAtLaunch(config, loadFailed: false)
        XCTAssertEqual(kept, shown.nsec, "halfway")
        SetupResume.finish(&config, .key)
        launch.forgetAtLaunch(config, loadFailed: true)
        XCTAssertEqual(kept, shown.nsec, "from the backup")
        launch.forgetAtLaunch(config, loadFailed: false)
        XCTAssertNil(kept)
    }

    /// The finishing save failed, and a launch took setup as done from .env:
    /// the account without its key. The kept key is the only copy.
    func testALaunchKeepsTheOnlyCopyOfTheAccountsKey() throws {
        let shown = try shownThenDied()
        var config = finished()
        config.ownerNcryptsec = ""
        config.ownerNpub = shown.npub
        config.accountCredentials = ["npub1other": "ncryptsec1other"]
        var launch = open()
        launch.forgetAtLaunch(config, loadFailed: false)
        XCTAssertEqual(kept, shown.nsec)
        // Nor one it can't read now.
        var unreadable = SetupNewKey(publicKey: { _ in nil }, keychain: keychain, privateGroup: "mine")
        config.ownerNpub = "npub1other"
        unreadable.forgetAtLaunch(config, loadFailed: false)
        XCTAssertEqual(kept, shown.nsec)
        // A read-only or signer account that isn't its own.
        config.ownerNpub = try XCTUnwrap(mint()).npub
        launch.forgetAtLaunch(config, loadFailed: false)
        XCTAssertNil(kept)
    }

    // MARK: Where it is called

    /// Key shown, Back, Bring an account, one step on, quit (Tron on #4129):
    /// a halfway save never removes it, only a finish read back from disk.
    func testOnlyAFinishedSetupRemovesIt() throws {
        let wizard = try app("Views/SetupWizard/SetupWizardView.swift")
        let calls = wizard.components(separatedBy: .newlines).filter { $0.contains(".forget()") }
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls.allSatisfy { $0.contains("if SetupNewKey.isDone(") })
        let finish = try XCTUnwrap(wizard.range(of: "private func saveAndComplete() {"))
        XCTAssertGreaterThan(try XCTUnwrap(wizard.range(of: ".forget()")).lowerBound, finish.lowerBound)
    }

    private func app(_ path: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent("HavenApp/" + path), encoding: .utf8)
    }

    func testTheLaunchLooksBeforeItFinishesSetup() throws {
        let load = try app("Services/ConfigService+HalfwaySetup.swift")
        let look = try XCTUnwrap(load.range(of: "forgetAtLaunch(config, loadFailed: loadFailed)"))
        let finish = try XCTUnwrap(load.range(of: "SetupResume.finish(&config, way)"))
        XCTAssertLessThan(look.lowerBound, finish.lowerBound)
    }

    /// A half-finished new key replaces nothing: the steps before the lock
    /// one show the next step without saving (`go(to:)` saves first).
    func testNothingOfANewAccountIsSavedBeforeTheLockStep() throws {
        let wizard = try app("Views/SetupWizard/SetupWizardView.swift")
        for step in SetupNewKeyTests.newAccountSteps {
            XCTAssertFalse(wizard.contains("go(to: \(step))"), "step \(step)")
            XCTAssertTrue(wizard.contains("show(\(step))"), "step \(step)")
        }
    }
    private static let newAccountSteps = [11, 15, 9, 18, 10]
}

private final class LockedKeychain: CredentialKeychain {
    private let refused = errSecInteractionNotAllowed
    func items(service: String) -> [CredentialKeychainItem] { [] }
    func read(service: String, account: String, group: String?) -> (data: Data?, status: OSStatus) { (nil, refused) }
    func add(service: String, account: String, data: Data, group: String?, accessible: String) -> OSStatus { refused }
    func updateData(service: String, account: String, group: String?, data: Data, accessible: String) -> OSStatus { refused }
    func updateAccessible(service: String, account: String, group: String?, to accessible: String) -> OSStatus { refused }
    func delete(service: String, account: String?, group: String?) -> OSStatus { refused }
}
