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

    private func start(_ gate: Gate, signer: String) -> Task<String, Error> {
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

    private func assertCancelled(_ task: Task<String, Error>, _ line: UInt = #line) async {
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
        let pubkey = try await new.value
        XCTAssertEqual(pubkey, "pubkey")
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
            XCTAssertEqual(adopted, "pubkey")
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
