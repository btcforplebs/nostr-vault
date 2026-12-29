import XCTest
@testable import MediaLogic

/// An article, recipe or poll counts as posted only once a relay took it
/// (lost work, A4).
@MainActor
final class PostLandingTests: XCTestCase {
    private let vault = "ws://127.0.0.1:3355"
    private let local: (String) -> Bool = { $0.contains("127.0.0.1") }

    /// Sends to fake relays: true = OK, false = refused, nil = never answers.
    private func post(_ relays: [String], _ answers: [String: Bool]) async -> (landed: Bool, kept: Int) {
        var kept = 0
        let landed = await PostLanding.deliver(to: relays, cap: 0.2, broadcast: { to, answer in
            for r in to {
                guard let ok = answers[r] else { continue }
                DispatchQueue.main.async { answer(r, ok, ok ? "" : "connection failed") }
            }
        }, keep: { kept += 1 })
        return (landed, kept)
    }

    func testASecondAccountOfflineIsNotPosted() async {
        let relays = PostLanding.relays(outside: ["wss://a", "wss://b"], ownVault: vault, vaultSendsForAuthor: false, isLoopback: local)
        XCTAssertEqual(relays, ["wss://a", "wss://b"], "this device's relay only stores it")
        let r = await post(relays, ["wss://a": false, "wss://b": false, vault: true])
        XCTAssertFalse(r.landed)
        XCTAssertEqual(r.kept, 0, "nothing is kept as if it were posted")
    }

    func testTheOwnerCanPostOfflineToTheirVault() async {
        let relays = PostLanding.relays(outside: ["wss://a"], ownVault: vault, vaultSendsForAuthor: true, isLoopback: local)
        let r = await post(relays, ["wss://a": false, vault: true])
        XCTAssertTrue(r.landed)
        XCTAssertEqual(r.kept, 1)
    }

    func testTheOwnerOfflineWithNoVaultRunningIsNotPosted() async {
        let relays = PostLanding.relays(outside: ["wss://a"], ownVault: nil, vaultSendsForAuthor: true, isLoopback: local)
        let r = await post(relays, ["wss://a": false])
        XCTAssertFalse(r.landed)
    }

    func testOneRelayIsEnoughAndSilenceIsNot() async {
        let one = await post(["wss://a", "wss://b"], ["wss://a": false, "wss://b": true])
        XCTAssertTrue(one.landed)
        let silent = await post(["wss://a", "wss://b"], ["wss://a": false])
        XCTAssertFalse(silent.landed)
        let none = await post([], [:])
        XCTAssertFalse(none.landed)
    }

    func testALoopbackAddressInTheRelayListDoesNotCountForAnotherAccount() {
        XCTAssertEqual(PostLanding.relays(outside: [vault, "wss://a", "wss://a"], ownVault: vault, vaultSendsForAuthor: false,
                                          isLoopback: local), ["wss://a"])
    }

    func testAVaultThatOnlyKeepsACopyDoesNotCount() async {
        let keeps = "wss://vault.example?pulled=1"
        let r = await post([keeps, "wss://a"], [keeps: true, "wss://a": false])
        XCTAssertFalse(r.landed)
        XCTAssertEqual(r.kept, 0)
        let alone = await post([keeps], [keeps: true])
        XCTAssertFalse(alone.landed)
        let both = await post([keeps, "wss://a"], [keeps: true, "wss://a": true])
        XCTAssertTrue(both.landed)
        XCTAssertTrue(PostLanding.counts("wss://vault.example"), "the owner's own list has it unmarked: it sends")
    }

    func testTryingAgainUnchangedSendsTheSameEvent() {
        let then = Date(timeIntervalSince1970: 1000)
        let held = UntakenPost(form: "text", event: "id1", at: then)
        XCTAssertEqual(held.event(for: "text", now: then.addingTimeInterval(60)), "id1")
        XCTAssertNil(held.event(for: "edited", now: then.addingTimeInterval(60)))
        XCTAssertNil(held.event(for: "text", now: then.addingTimeInterval(3600)))
    }
}
