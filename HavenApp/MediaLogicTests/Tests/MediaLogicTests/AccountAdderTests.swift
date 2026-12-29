import XCTest
@testable import MediaLogic

/// Settings › Add Account: what each kind of add saves, and that it never
/// touches the current account, never overwrites a key, and leaves nothing
/// behind when it fails or is cancelled.
@MainActor
final class AccountAdderTests: XCTestCase {
    private let owner = AccountAdderTests.npub("a"), active = AccountAdderTests.npub("b")
    private let new = AccountAdderTests.npub("c"), newHex = AccountAdderTests.hex("c")
    private let host = AccountAdderTests.hex("d")
    private var link: String { "bunker://\(host)?relay=wss://relay.example.com&secret=once" }

    private static func hex(_ c: Character) -> String { String(repeating: c, count: 64) }
    private static func npub(_ c: Character) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex(c))!)! }

    private var store: FakeStore!
    private var signer: FakeSigner!
    private var before: Data!
    private var adder: AccountAdder { AccountAdder(store: store, signer: signer) }

    override func setUp() async throws {
        store = FakeStore()
        signer = FakeSigner()
        // The owner signs with a bunker; the account in use has a local key.
        store.config.hasCompletedSetup = true
        store.config.ownerNpub = owner
        store.config.whitelistedNpubs = [active]
        store.config.activeAccountNpub = active
        store.config.accountCredentials[active] = "active-key"
        store.passwords[active] = "active-pw"
        store.config.accountBunkerConfigs[owner] = AccountBunkerConfig(
            bunkerURI: "bunker://\(Self.hex("e"))?relay=wss://r.example.com", signerPubkey: Self.hex("e"),
            relayURL: "wss://r.example.com", clientSecretKey: "owner-sk", clientPubkey: "owner-pk")
        before = try snapshot()
    }

    /// The whole saved config, secrets included.
    private func snapshot() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return try e.encode(store.config)
    }

    private func assertUntouched(_ line: UInt = #line) throws {
        XCTAssertEqual(try snapshot(), before, line: line)
        XCTAssertEqual(store.passwords, [active: "active-pw"], line: line)
    }

    private func assertCurrentAccountUntouched(_ line: UInt = #line) throws {
        XCTAssertEqual(store.config.activeAccountNpub, active, line: line)
        XCTAssertEqual(store.config.accountCredentials[active], "active-key", line: line)
        XCTAssertEqual(store.passwords[active], "active-pw", line: line)
        XCTAssertEqual(store.config.accountBunkerConfigs[owner]?.clientSecretKey, "owner-sk", line: line)
        XCTAssertEqual(store.config.nip46BunkerURI, "", line: line)
    }

    private func assertAlreadyHere(_ line: UInt = #line, _ body: () async throws -> Void) async throws {
        do { try await body(); XCTFail("added", line: line) } catch {
            XCTAssertEqual(error as? AccountAdder.Problem, .alreadyHere, line: line)
        }
        try assertUntouched(line)
    }

    // MARK: What each kind saves

    func testNpubAddsViewOnly() throws {
        try adder.addReadOnly(npub: new)
        XCTAssertEqual(store.config.whitelistedNpubs, [active, new])
        XCTAssertFalse(store.config.hasStoredCredential(npub: new))
        XCTAssertFalse(store.config.hasSigner(npub: new))
        XCTAssertGreaterThan(store.saves, 0)
        try assertCurrentAccountUntouched()
    }

    func testKeyIsKeptAsImportKeyKeepsIt() throws {
        try adder.addKey(npub: new, nsec: "nsec", password: "pw")
        XCTAssertEqual(store.config.whitelistedNpubs, [active, new])
        XCTAssertEqual(store.config.accountCredentials[new], "locked(nsec)")
        XCTAssertEqual(store.passwords[new], "pw")
        try assertCurrentAccountUntouched()
    }

    func testSignerIsStoredForItsOwnAccountWithoutTheSpentSecret() async throws {
        signer.answer = { self.newHex }
        try await adder.addSigner(link: link, isCancelled: { false })
        XCTAssertEqual(store.config.whitelistedNpubs, [active, new])
        let saved = try XCTUnwrap(store.config.accountBunkerConfigs[new])
        XCTAssertEqual(saved.signerPubkey, host)
        XCTAssertEqual(saved.relayURL, "wss://relay.example.com")
        XCTAssertEqual(saved.clientSecretKey, "made-sk")
        XCTAssertEqual(saved.clientPubkey, "made-pk")
        XCTAssertEqual(saved.secret, "")
        XCTAssertFalse(saved.bunkerURI.contains("secret"))
        XCTAssertTrue(signer.links.first!.contains("secret=once"))
        XCTAssertEqual(store.config.signingMode(for: new), "nip46")
        XCTAssertEqual(signer.dropped, [])
        try assertCurrentAccountUntouched()
    }

    func testASignInButtonsOwnClientKeyIsUsed() async throws {
        signer.answer = { self.newHex }
        try await adder.addSigner(link: link, clientKey: ("paired-sk", "paired-pk"), isCancelled: { false })
        XCTAssertEqual(store.config.accountBunkerConfigs[new]?.clientSecretKey, "paired-sk")
        XCTAssertEqual(signer.clientSecrets, ["paired-sk"])
    }

    func testViewOnlyAccountCanBeGivenAKeyOrSigner() async throws {
        store.config.whitelistedNpubs = [active, new]
        try adder.addKey(npub: new, nsec: "nsec", password: "pw")
        XCTAssertEqual(store.config.whitelistedNpubs, [active, new])
        XCTAssertTrue(store.config.hasStoredCredential(npub: new))
    }

    // MARK: Already here

    func testAnAccountThatIsHereKeepsItsKey() async throws {
        for npub in [owner, active] {
            try await assertAlreadyHere { try self.adder.addReadOnly(npub: npub) }
            try await assertAlreadyHere { try self.adder.addKey(npub: npub, nsec: "other", password: "other") }
        }
        signer.answer = { Self.hex("b") }
        try await assertAlreadyHere { try await self.adder.addSigner(link: self.link, isCancelled: { false }) }
        XCTAssertEqual(signer.dropped, [host])
    }

    func testTheCurrentAccountIsNotGivenAKeyEvenWhenViewOnly() async throws {
        store.config.accountCredentials[active] = nil
        store.passwords = [:]
        XCTAssertThrowsError(try adder.addKey(npub: active, nsec: "nsec", password: "pw"))
        XCTAssertNil(store.config.accountCredentials[active])
    }

    func testASignerInUseIsNeverLoggedInToAgain() async throws {
        do {
            try await adder.addSigner(link: "bunker://\(Self.hex("e"))?relay=wss://x.example.com", isCancelled: { false })
            XCTFail("added")
        } catch { XCTAssertEqual(error as? AccountAdder.Problem, .signerInUse) }
        XCTAssertEqual(signer.links, [])
        XCTAssertEqual(signer.dropped, [])
        try assertUntouched()
    }

    // MARK: Failed or cancelled

    func testAKeyThatCannotBeSavedLeavesNothing() throws {
        store.keychainRefuses = true
        XCTAssertThrowsError(try adder.addKey(npub: new, nsec: "nsec", password: "pw")) {
            XCTAssertEqual($0 as? AccountAdder.Problem, .keyNotSaved)
        }
        try assertUntouched()
        store.keychainRefuses = false
        store.encryptFails = true
        XCTAssertThrowsError(try adder.addKey(npub: new, nsec: "nsec", password: "pw"))
        try assertUntouched()
    }

    func testASignerThatDoesNotAnswerLeavesNothing() async throws {
        for answer in [{ nil }, { "nonsense" }, { throw NostrKeyEntry.Problem("no FIPS Node") }] as [() throws -> String?] {
            signer.answer = answer
            signer.dropped = []
            do { try await adder.addSigner(link: link, isCancelled: { false }); XCTFail("added") } catch {}
            XCTAssertEqual(signer.dropped, [host])
            try assertUntouched()
        }
    }

    func testCancelledWhileTheSignerAnswersLeavesNothing() async throws {
        var cancelled = false
        signer.answer = { cancelled = true; return self.newHex }
        do {
            try await adder.addSigner(link: link, isCancelled: { cancelled })
            XCTFail("added")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(signer.dropped, [host])
        try assertUntouched()
    }

    func testACancelledTryDoesNotCloseANewerOnesSession() async throws {
        // The newer try starts and succeeds while the first is still waiting.
        var cancelled = false
        signer.answer = {
            self.signer.answer = { self.newHex }
            cancelled = true
            return self.newHex
        }
        signer.whileWaiting = {
            self.signer.whileWaiting = nil
            try? await self.adder.addSigner(link: self.link, isCancelled: { false })
        }
        do { try await adder.addSigner(link: link, isCancelled: { cancelled }); XCTFail("added") } catch {}
        XCTAssertEqual(signer.dropped, [])
        XCTAssertTrue(store.config.hasSigner(npub: new))
    }

    func testTaskCancelEndsTheWaitAtOnceAndALateLoginSavesNothing() async throws {
        let gate = Gate()
        signer.answer = { self.newHex }
        signer.whileWaiting = { await gate.wait() }
        let add = Task { try await self.adder.addSigner(link: self.link, isCancelled: { false }) }
        await gate.reached()
        add.cancel()
        do { try await add.value; XCTFail("added") } catch { XCTAssertTrue(error is CancellationError) }
        // The login is still out: nothing to close yet, nothing saved.
        XCTAssertEqual(signer.dropped, [])
        gate.open()
        await settle()
        XCTAssertEqual(signer.dropped, [host])
        try assertUntouched()
    }

    /// Setup, where the signer didn't answer, up to the point it is finished with a key instead.
    private func signerFailsInSetup() async {
        store.config.hasCompletedSetup = false
        let signIn = SetupSignerPairing(store: store, connect: { throw NostrKeyEntry.Problem("no answer") }, closeLate: { _ in })
        do {
            _ = try await signIn.pair {
                $0.nip46SignerPubkey = self.host
                $0.nip46BunkerURI = self.link
            }
            XCTFail("connected")
        } catch { XCTAssertFalse(error is CancellationError, "the connect ran and failed") }
        XCTAssertEqual(store.config.nip46SignerPubkey, host, "the failed link stays for another try")
    }

    func testASignerThatFailedAtSignInCanBeAddedLater() async throws {
        await signerFailsInSetup()
        // Finishing setup clears the failed link.
        SetupSignerPairing.save(nil, finishing: true, in: &store.config)
        store.config.hasCompletedSetup = true
        XCTAssertEqual(store.config.nip46SignerPubkey, "")
        signer.answer = { self.newHex }
        try await adder.addSigner(link: link, isCancelled: { false })
        XCTAssertTrue(store.config.hasSigner(npub: new))
    }

    func testAFailedLinkAnOlderVersionLeftBehindDoesNotBlockTheSigner() async throws {
        await signerFailsInSetup()
        // Older versions finished setup with the failed link still saved.
        store.config.hasCompletedSetup = true
        signer.answer = { self.newHex }
        try await adder.addSigner(link: link, isCancelled: { false })
        XCTAssertTrue(store.config.hasSigner(npub: new))
    }

    func testTheSharedFieldsCountWhileTheySign() async throws {
        store.config.signingMode = "nip46"
        store.config.nip46SignerPubkey = host
        do { try await adder.addSigner(link: link, isCancelled: { false }); XCTFail("added") } catch {
            XCTAssertEqual(error as? AccountAdder.Problem, .signerInUse)
        }
        XCTAssertEqual(signer.links, [])
    }

    func testARetryUsesTheKeyOfTheCancelledLoginStillRunning() async throws {
        signer.newKeysDiffer = true
        signer.answer = { self.newHex }
        let gate = Gate()
        signer.whileWaiting = { await gate.wait() }
        let first = Task { try await self.adder.addSigner(link: self.link, isCancelled: { false }) }
        await gate.reached()
        first.cancel()
        do { try await first.value; XCTFail("added") } catch {}
        signer.whileWaiting = nil
        try await adder.addSigner(link: link, isCancelled: { false })
        XCTAssertEqual(signer.clientSecrets, ["made-sk-1", "made-sk-1"])
        XCTAssertEqual(store.config.accountBunkerConfigs[new]?.clientSecretKey, "made-sk-1")
        XCTAssertEqual(store.config.accountBunkerConfigs[new]?.clientPubkey, "made-pk-1")
        gate.open()
        await settle()
        XCTAssertEqual(signer.dropped, [])
        // Nothing running any more: the next login gets a key of its own.
        store.config.accountBunkerConfigs[new] = nil
        store.config.whitelistedNpubs = [active]
        try await adder.addSigner(link: link, isCancelled: { false })
        XCTAssertEqual(signer.clientSecrets.last, "made-sk-2")
    }

    func testABrokenLinkIsRefusedBeforeAnyLogin() async throws {
        do { try await adder.addSigner(link: "bunker://\(host)?fips=nope&relay=wss://r.example.com", isCancelled: { false }); XCTFail("added") } catch {
            XCTAssertEqual(error as? AccountAdder.Problem, .badSignerLink)
        }
        XCTAssertEqual(signer.links, [])
        try assertUntouched()
    }
}

@MainActor
private final class FakeStore: AccountAddStore {
    var config = HavenConfig()
    var passwords: [String: String] = [:]
    var saves = 0
    var keychainRefuses = false
    var encryptFails = false

    func setCredential(nsec: String, password: String, forNpub npub: String) throws {
        if encryptFails { throw NostrKeyEntry.Problem("encrypt") }
        config.accountCredentials[npub] = "locked(\(nsec))"
        passwords[npub] = keychainRefuses ? "damaged" : password
        save()
    }
    func setBunkerConfig(_ bunkerConfig: AccountBunkerConfig, forNpub npub: String) { config.accountBunkerConfigs[npub] = bunkerConfig }
    func setSigningMode(_ mode: String, forNpub npub: String) { config.accountSigningModes[npub] = mode }
    func save() { saves += 1 }
    func storedPassword(forNpub npub: String) -> String? { passwords[npub] }
    func setStoredPassword(_ password: String?, forNpub npub: String) { passwords[npub] = password }
}

@MainActor
private final class FakeSigner: AccountAddSigner {
    var answer: () throws -> String? = { nil }
    var whileWaiting: (() async -> Void)?
    var links: [String] = [], clientSecrets: [String] = [], dropped: [String] = []

    var newKeysDiffer = false
    private var keysMade = 0

    func newClientKey() -> (secret: String, pubkey: String)? {
        keysMade += 1
        return newKeysDiffer ? ("made-sk-\(keysMade)", "made-pk-\(keysMade)") : ("made-sk", "made-pk")
    }
    func login(clientSecret: String, link: String) async throws -> String? {
        links.append(link)
        clientSecrets.append(clientSecret)
        await whileWaiting?()
        return try answer()
    }
    func drop(host: String) { dropped.append(host) }
}
