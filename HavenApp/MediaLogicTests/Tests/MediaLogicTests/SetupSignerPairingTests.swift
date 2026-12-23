import XCTest
@testable import MediaLogic

/// Holds a fake signer's answer until the test lets it go.
@MainActor
final class Gate {
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation {
            held = $0
            arrived?.resume()
            arrived = nil
        }
    }
    func reached() async {
        if held == nil { await withCheckedContinuation { arrived = $0 } }
    }
    func open() {
        held?.resume()
        held = nil
    }
}

/// Lets work already queued on the main actor finish.
@MainActor
func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// Sign-in's signer connect: Cancel, then the connect finishes late.
@MainActor
final class SetupSignerPairingTests: XCTestCase {
    private final class Store: SignerPairingStore {
        var config = HavenConfig()
        func save() {}
    }

    private let store = Store()
    private var closed: [String] = []

    private func pairing(_ gate: Gate?, answer: Result<String, Error> = .success("pubkey")) -> SetupSignerPairing {
        SetupSignerPairing(store: store, connect: {
            await gate?.wait()
            return try answer.get()
        }, closeLate: { self.closed.append($0) })
    }

    private func start(_ gate: Gate, signer: String) -> Task<SetupSignerPairing.Connected, Error> {
        Task { try await self.pairing(gate).pair {
            $0.nip46SignerPubkey = signer
            $0.nip46BunkerURI = "bunker://\(signer)"
            $0.nip46ClientSecretKey = "\(signer)-sk"
            $0.nip46ClientPubkey = "\(signer)-pk"
        } }
    }

    private func assertNoSigner(_ line: UInt = #line) {
        XCTAssertEqual(SetupSignerPairing.Fields(store.config), SetupSignerPairing.Fields(HavenConfig()), line: line)
    }

    private func assertCancelled(_ task: Task<SetupSignerPairing.Connected, Error>, _ line: UInt = #line) async {
        do { _ = try await task.value; XCTFail("finished", line: line) } catch {
            XCTAssertTrue(error is CancellationError, line: line)
        }
    }

    /// A setup window left open after setup is done touches no live account.
    func testNothingIsSavedOnceSetupIsDone() async {
        store.config.hasCompletedSetup = true
        store.config.nip46SignerPubkey = "live"
        let before = SetupSignerPairing.Fields(store.config)
        await assertCancelled(start(Gate(), signer: "one"))
        XCTAssertEqual(SetupSignerPairing.Fields(store.config), before)
    }

    /// Setup finished elsewhere while this signer connected.
    func testSetupFinishedDuringTheConnectIsLeftAlone() async {
        let gate = Gate()
        let task = start(gate, signer: "one")
        await gate.reached()
        store.config.hasCompletedSetup = true
        store.config.signingMode = "local"
        store.config.nip46SignerPubkey = "live"
        let live = SetupSignerPairing.Fields(store.config)
        gate.open()
        await assertCancelled(task)
        XCTAssertEqual(SetupSignerPairing.Fields(store.config), live)
        XCTAssertEqual(closed, ["one"])
    }

    func testCancelThenTheConnectFinishesLate() async {
        let gate = Gate()
        let task = start(gate, signer: "one")
        await gate.reached()
        XCTAssertEqual(store.config.signingMode, "nip46")
        task.cancel()
        await assertCancelled(task)
        assertNoSigner()
        gate.open()
        await settle()
        assertNoSigner()
        XCTAssertEqual(closed, ["one"])
    }

    func testANewTryIsNotResetByTheOldOneEnding() async throws {
        let first = Gate(), second = Gate()
        let old = start(first, signer: "one")
        await first.reached()
        old.cancel()
        // Begun before the cancelled one has put anything back.
        let new = start(second, signer: "two")
        await second.reached()
        await assertCancelled(old)
        first.open()
        await settle()
        XCTAssertEqual(store.config.nip46SignerPubkey, "two")
        XCTAssertEqual(store.config.nip46ClientSecretKey, "two-sk")
        XCTAssertEqual(store.config.signingMode, "nip46")
        second.open()
        let connected = try await new.value
        XCTAssertEqual(connected.pubkey, "pubkey")
        XCTAssertEqual(store.config.nip46SignerPubkey, "two")
    }

    func testCancellingTheNewTryTooLeavesNoSigner() async {
        let first = Gate(), second = Gate()
        let old = start(first, signer: "one")
        await first.reached()
        old.cancel()
        let new = start(second, signer: "two")
        await second.reached()
        new.cancel()
        await assertCancelled(new)
        await assertCancelled(old)
        first.open()
        second.open()
        await settle()
        assertNoSigner()
    }

    /// Neither try is cancelled by its screen; the first signer lands
    /// before or after the second.
    func testOnlyTheNewerOfTwoOverlappingTriesIsAdopted() async throws {
        for oldLandsFirst in [true, false] {
            store.config = HavenConfig()
            closed = []
            let first = Gate(), second = Gate()
            let old = start(first, signer: "one")
            await first.reached()
            let new = start(second, signer: "two")
            await second.reached()
            for gate in oldLandsFirst ? [first, second] : [second, first] {
                gate.open()
                await settle()
            }
            await assertCancelled(old)
            let adopted = try await new.value
            XCTAssertEqual(adopted.pubkey, "pubkey")
            XCTAssertEqual(store.config.nip46SignerPubkey, "two")
            XCTAssertEqual(store.config.nip46ClientSecretKey, "two-sk")
            XCTAssertEqual(store.config.signingMode, "nip46")
            XCTAssertEqual(closed, ["one"])
        }
    }

    func testAFailedConnectGoesBackToLocalSigning() async {
        do {
            _ = try await pairing(nil, answer: .failure(NostrKeyEntry.Problem("no"))).pair { $0.nip46SignerPubkey = "one" }
            XCTFail("finished")
        } catch { XCTAssertEqual(error.localizedDescription, "no") }
        XCTAssertEqual(store.config.signingMode, "local")
        XCTAssertEqual(closed, [])
    }

    // MARK: Two setup windows

    private let hexA = String(repeating: "a", count: 64), hexB = String(repeating: "b", count: 64)
    private func npub(_ hex: String) -> String { Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex)!)! }

    /// Signer A connected for account A in one window.
    private func connectA() async throws -> SetupSignerPairing.Connected {
        try await pairing(nil, answer: .success(hexA)).pair {
            $0.nip46SignerPubkey = "one"
            $0.nip46RelayURL = "wss://one.example.com"
            $0.nip46BunkerURI = "bunker://one"
            $0.nip46ClientSecretKey = "one-sk"
            $0.nip46ClientPubkey = "one-pk"
        }
    }

    /// As the wizard saves.
    private func save(_ hex: String, _ signer: SetupSignerPairing.Connected?, finishing: Bool = true) {
        store.config.ownerNpub = npub(hex)
        SetupSignerPairing.save(signer, finishing: finishing, in: &store.config)
        store.config.setupMode = "full"
        store.config.hasCompletedSetup = finishing
    }

    private func assertA(_ line: UInt = #line) {
        let entry = AccountBunkerConfig(bunkerURI: "bunker://one", signerPubkey: "one", relayURL: "wss://one.example.com",
                                        secret: "", clientSecretKey: "one-sk", clientPubkey: "one-pk")
        XCTAssertEqual(store.config.accountBunkerConfigs, [npub(hexA): entry], line: line)
        XCTAssertEqual(store.config.nip46SignerPubkey, "one", line: line)
        XCTAssertEqual(store.config.nip46ClientSecretKey, "one-sk", line: line)
        XCTAssertEqual(store.config.signingMode(for: npub(hexA)), "nip46", line: line)
    }

    /// The bug: account A was saved with signer B's key, relay and app key.
    func testFinishingWhileAnotherWindowConnectsSavesItsOwnSigner() async throws {
        let mine = try await connectA()
        let gate = Gate()
        let other = start(gate, signer: "two")
        await gate.reached()
        save(hexA, mine)
        assertA()
        gate.open()
        await assertCancelled(other)
        assertA()
        XCTAssertEqual(closed, ["two"])
    }

    /// The other window's signer had already connected, or its user cancels.
    func testFinishingAfterAnotherWindowConnectedOrCancelled() async throws {
        let mine = try await connectA()
        _ = try await pairing(nil).pair { $0.nip46SignerPubkey = "two"; $0.nip46RelayURL = "wss://two" }
        save(hexA, mine)
        assertA()

        store.config = HavenConfig()
        let gate = Gate()
        let other = start(gate, signer: "two")
        await gate.reached()
        save(hexA, mine)
        other.cancel()
        await assertCancelled(other)
        gate.open()
        await settle()
        assertA()
    }

    /// An account with a key, or read-only, gets no signer at all.
    func testAnAccountWithoutASignerGetsNone() async {
        store.config.accountBunkerConfigs[npub(hexB)] = AccountBunkerConfig(signerPubkey: "kept")
        store.config.accountBunkerConfigs[npub(hexA)] = AccountBunkerConfig(signerPubkey: "two")
        let gate = Gate()
        let other = start(gate, signer: "two")
        await gate.reached()
        save(hexA, nil)
        gate.open()
        await assertCancelled(other)
        XCTAssertEqual(store.config.accountBunkerConfigs, [npub(hexB): AccountBunkerConfig(signerPubkey: "kept")])
        XCTAssertEqual(store.config.nip46SignerPubkey, "")
        XCTAssertEqual(store.config.nip46ClientSecretKey, "")
        XCTAssertEqual(store.config.signingMode(for: npub(hexA)), "local")
    }

    func testASignerIsNeverSavedWithAnotherAccount() async throws {
        let mine = try await connectA()
        save(hexB, mine)
        XCTAssertEqual(store.config.accountBunkerConfigs, [:])
        XCTAssertEqual(store.config.nip46SignerPubkey, "")
    }

    /// Setup left halfway after the step was saved, with the other window
    /// connected: the launch that finishes setup uses the right signer.
    func testAHalfwaySetupIsFinishedWithItsOwnSigner() async throws {
        let mine = try await connectA()
        _ = try await pairing(nil).pair { $0.nip46SignerPubkey = "two"; $0.nip46ClientSecretKey = "two-sk" }
        save(hexA, mine, finishing: false)
        XCTAssertEqual(store.config.accountBunkerConfigs, [:])
        XCTAssertEqual(SetupResume.way(store.config, storedKey: { .none }), .signer)
        SetupResume.finish(&store.config, .signer)
        assertA()
    }

    /// A connect that failed because an account was saved meanwhile may have
    /// left a session open.
    func testAReplacedTryThatFailsIsClosedToo() async {
        let gate = Gate()
        let other = Task { try await self.pairing(gate, answer: .failure(NostrKeyEntry.Problem("other account")))
            .pair { $0.nip46SignerPubkey = "two" } }
        await gate.reached()
        save(hexA, nil)
        gate.open()
        do { _ = try await other.value; XCTFail("finished") } catch {}
        XCTAssertEqual(closed, ["two"])
        XCTAssertEqual(store.config.nip46SignerPubkey, "")
    }

    // MARK: Loading a signer's details saved before there were entries

    private func loaded(done: Bool, mode: String) throws -> HavenConfig {
        var config = HavenConfig()
        config.ownerNpub = npub(hexA)
        config.signingMode = "nip46"
        config.nip46SignerPubkey = "two"
        config.nip46BunkerURI = "bunker://two"
        config.setupMode = mode
        config.hasCompletedSetup = done
        return try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(config))
    }

    /// Quit while signer B was still connecting beside account A.
    func testASignerThatHasNotAnsweredIsNotFiledAtLoad() throws {
        XCTAssertEqual(try loaded(done: false, mode: SetupResume.signerPending).accountBunkerConfigs, [:])
    }

    /// A finished account from an older version still gets its own entry.
    func testAnOldSignerLinkIsStillFiledAtLoad() throws {
        for (done, mode) in [(true, "full"), (true, SetupResume.signerPending), (false, "full")] {
            XCTAssertEqual(try loaded(done: done, mode: mode).accountBunkerConfigs[npub(hexA)]?.signerPubkey, "two", "\(done) \(mode)")
        }
    }

    func testOnlyTheCurrentTryMayTouchTheScreen() {
        var tries = SignInTries()
        let old = tries.begin()
        XCTAssertTrue(tries.isCurrent(old))
        tries.cancel()
        XCTAssertFalse(tries.isCurrent(old))
        let new = tries.begin()
        XCTAssertFalse(tries.isCurrent(old))
        XCTAssertTrue(tries.isCurrent(new))
    }
}
