import XCTest
@testable import MediaLogic

/// Connect Remote Signer: Cancel didn't stop the try. Failing late it took
/// away the account's link, even a good one made since; approved late it
/// moved the account to that signer.
@MainActor
final class SignerLinkSwitchTests: XCTestCase {
    private final class Store: SignerLinkStore {
        var config = HavenConfig()
        func save() {}
        func setBunkerConfig(_ link: AccountBunkerConfig, forNpub npub: String) { config.accountBunkerConfigs[npub] = link }
        func setSigningMode(_ mode: String, forNpub npub: String) { config.accountSigningModes[npub] = mode }
        func restoreSigning(link: AccountBunkerConfig?, mode: String?, forNpub npub: String) {
            config.accountBunkerConfigs[npub] = link
            config.accountSigningModes[npub] = mode
        }
    }

    /// A signer that answers when told to.
    private final class Signer {
        private var waiting: CheckedContinuation<Void, Error>?
        func wait() async throws { try await withCheckedThrowingContinuation { waiting = $0 } }
        func answer(_ error: Error? = nil) async {
            while waiting == nil { await Task.yield() }
            if let error { waiting?.resume(throwing: error) } else { waiting?.resume() }
            waiting = nil
        }
        func asked() async { while waiting == nil { await Task.yield() } }
    }

    private func link(_ name: String) -> AccountBunkerConfig {
        AccountBunkerConfig(bunkerURI: "bunker://\(name)", signerPubkey: name, relayURL: "", secret: "", clientSecretKey: name, clientPubkey: name)
    }

    private func store(_ old: String?) -> Store {
        let s = Store()
        s.config.ownerNpub = "me"
        if let old {
            s.config.accountBunkerConfigs["me"] = link(old)
            s.config.accountSigningModes["me"] = "nip46"
        } else {
            s.config.accountSigningModes["me"] = "local"
        }
        return s
    }

    private func start(_ sheet: SignerLinkSwitch, _ name: String, _ store: Store, _ signer: Signer) -> Task<String, Never> {
        Task {
            do {
                try await sheet.connect(link(name), npub: "me", store: store) { try await signer.wait() }
                return "connected"
            } catch is CancellationError { return "cancelled" } catch { return "failed" }
        }
    }

    func testCancelPutsBackWhatWasThereAndALateAnswerChangesNothing() async {
        for old in ["old", nil] {
            for late in [URLError(.timedOut), nil] as [Error?] {
                let store = store(old), sheet = SignerLinkSwitch(), signer = Signer()
                let before = store.config.accountBunkerConfigs["me"], mode = store.config.accountSigningModes["me"]
                let attempt = start(sheet, "dead", store, signer)
                await signer.asked()
                XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, "dead")
                sheet.cancel()
                XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, before?.signerPubkey)
                await signer.answer(late)
                let result = await attempt.value
                XCTAssertEqual(result, "cancelled")
                XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, before?.signerPubkey)
                XCTAssertEqual(store.config.accountSigningModes["me"], mode)
            }
        }
    }

    func testAGoodLinkMadeSinceSurvivesTheOldTrysFailure() async {
        let store = store(nil), first = SignerLinkSwitch(), second = SignerLinkSwitch(), dead = Signer(), good = Signer()
        let old = start(first, "dead", store, dead)
        await dead.asked()
        first.cancel()
        let new = start(second, "good", store, good)
        await good.answer()
        let connected = await new.value
        XCTAssertEqual(connected, "connected")
        await dead.answer(URLError(.timedOut))
        _ = await old.value
        first.cancel()
        second.cancel() // the sheet closing after it worked
        XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, "good")
        XCTAssertEqual(store.config.accountSigningModes["me"], "nip46")
    }

    func testAFailureKeepsTheLinkThatWorked() async {
        let store = store("old"), sheet = SignerLinkSwitch(), signer = Signer()
        let attempt = start(sheet, "wrong", store, signer)
        await signer.answer(URLError(.timedOut))
        let result = await attempt.value
        XCTAssertEqual(result, "failed")
        XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, "old")
    }

    func testANewerTryInTheSameSheetEndsTheOneBefore() async {
        let store = store("old"), sheet = SignerLinkSwitch(), a = Signer(), b = Signer()
        let first = start(sheet, "a", store, a)
        await a.asked()
        let second = start(sheet, "b", store, b)
        await b.asked()
        await a.answer()
        let ended = await first.value
        XCTAssertEqual(ended, "cancelled")
        XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, "b")
        await b.answer(URLError(.timedOut))
        _ = await second.value
        XCTAssertEqual(store.config.accountBunkerConfigs["me"]?.signerPubkey, "old", "back to the one before both")
    }

    /// Dead link, Cancel, then a new link to the same signer: when the dead
    /// one gave up, it closed the new one's session.
    func testALoginThatFailedClosesNoSession() {
        let config = store("good").config
        XCTAssertFalse(SignerLinkSwitch.closesSession(lateAnswer: nil, clientSecretKey: "dead", config: config))
        XCTAssertFalse(SignerLinkSwitch.closesSession(lateAnswer: "", clientSecretKey: "dead", config: config))
        XCTAssertTrue(SignerLinkSwitch.closesSession(lateAnswer: "me", clientSecretKey: "dead", config: config), "one that logged in did store one")
        XCTAssertFalse(SignerLinkSwitch.closesSession(lateAnswer: "me", clientSecretKey: "good", config: config), "still an account's")
    }

    /// A try that came to nothing left the engine started for that signer
    /// running. It stays only for an account that signs with it.
    func testOnlyASignerAnAccountSignsWithKeepsItsEngine() {
        var config = store("used").config
        config.hasCompletedSetup = true
        XCTAssertTrue(config.signsWithSigner("used"))
        XCTAssertTrue(config.signsWithSigner("USED"))
        XCTAssertFalse(config.signsWithSigner("tried"))
        config.accountSigningModes["me"] = "local"
        XCTAssertFalse(config.signsWithSigner("used"), "the link is kept, the account signs with its key")
        config.accountBunkerConfigs["other"] = link("used")
        XCTAssertTrue(config.signsWithSigner("used"), "another account's signer")

        var setup = HavenConfig()
        setup.signingMode = "nip46"
        setup.nip46BunkerURI = "bunker://used"
        XCTAssertTrue(setup.signsWithSigner("used"), "setup keeps its link in the shared fields")
        setup.hasCompletedSetup = true
        XCTAssertFalse(setup.signsWithSigner("used"))
    }

    /// Any try that doesn't end signed in (no path, no answer, a refused
    /// answer, Cancel) has its engine looked at, after the old link is back.
    func testEveryTryThatDoesNotSignInReleasesItsPath() throws {
        let connect = try AppSource.part(of: "Services/NIP46Service.swift", from: "private func performConnect(", to: "var lastSignerAnswer")
        let armed = try XCTUnwrap(connect.range(of: "defer { if !signedIn { releaseFipsPathIfUnused(link: link) } }"))
        let lookup = try XCTUnwrap(connect.range(of: "try await resolveFipsLink("))
        XCTAssertLessThan(armed.lowerBound, lookup.lowerBound)
        // Only the two ways out that are signed in say so.
        XCTAssertEqual(connect.components(separatedBy: "signedIn = true").count - 1, 2)
        XCTAssertTrue(connect.contains("signedIn = true\n                return cached"))
        XCTAssertTrue(connect.contains("signedIn = true\n        return pubkey"))

        let release = try AppSource.part(of: "Services/NIP46/NIP46Service+Fips.swift", from: "func releaseFipsPathIfUnused", to: "/// How long")
        let waited = try XCTUnwrap(release.range(of: "Task.sleep(nanoseconds: Self.unusedFipsPathDelay)"))
        let asked = try XCTUnwrap(release.range(of: "signsWithSigner(info.signerPubkey)"))
        let released = try XCTUnwrap(release.range(of: "FipsSignerLink.release(signer: info.signerPubkey)"))
        XCTAssertLessThan(waited.lowerBound, asked.lowerBound)
        XCTAssertLessThan(asked.lowerBound, released.lowerBound)
        XCTAssertTrue(release.contains("!AccountAdder.isLoggingIn(to: info.signerPubkey)"))
    }

    func testTheSheetAndTheConnectStopOnCancel() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let sheet = try String(contentsOf: app.appendingPathComponent("Views/Settings/ConnectSignerSheetView.swift"), encoding: .utf8)
        XCTAssertFalse(sheet.contains("removeBunkerConfig"))
        XCTAssertFalse(sheet.contains(".setBunkerConfig("))
        XCTAssertTrue(sheet.contains(".onDisappear { stop() }"))
        let service = try String(contentsOf: app.appendingPathComponent("Services/NIP46Service.swift"), encoding: .utf8)
        let answered = try XCTUnwrap(service.range(of: "NIP46ConnectC(p[0], p[1])"))
        let checked = try XCTUnwrap(service.range(of: "if Task.isCancelled {"))
        let used = try XCTUnwrap(service.range(of: "connectionState = .connected\n        connectedSignerPubkey = pubkey"))
        XCTAssertLessThan(answered.lowerBound, checked.lowerBound)
        XCTAssertLessThan(checked.lowerBound, used.lowerBound)
        XCTAssertTrue(service.contains("if SignerLinkSwitch.closesSession(lateAnswer: signerPubkey, clientSecretKey: clientSK"))
    }
}
