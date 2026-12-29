import XCTest
@testable import MediaLogic

/// Setup left halfway: a saved account that can sign opens the app, anything
/// else the first screen (Tod 2026-12-22).
final class SetupResumeTests: XCTestCase {
    private let npub = Bech32.encode(hrp: "npub", data: Bech32.hexToData("3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d")!)!

    private func config(key: Bool = false) -> HavenConfig {
        var c = HavenConfig.default
        c.hasCompletedSetup = false
        c.ownerNpub = npub
        if key { c.ownerNcryptsec = "ncryptsec1saved" }
        return c
    }

    private func connected() -> HavenConfig {
        var c = config()
        c.signingMode = "nip46"
        c.setupMode = "full"
        c.nip46SignerPubkey = String(repeating: "a", count: 64)
        c.nip46RelayURL = "wss://relay.example.com"
        c.nip46BunkerURI = "bunker://\(c.nip46SignerPubkey)?relay=wss://relay.example.com"
        c.nip46Secret = ""
        return c
    }

    private func way(_ c: HavenConfig, _ stored: SetupOwnerKey.Stored = .none) -> SetupResume.Way? {
        SetupResume.way(c, storedKey: { stored })
    }

    func testAMatchingKeyFinishesSetup() {
        var c = config(key: true)
        XCTAssertEqual(way(c, .matches), .key)
        SetupResume.finish(&c, .key)
        XCTAssertTrue(c.hasCompletedSetup)
        XCTAssertEqual(c.signingMode, "local")
        XCTAssertEqual(c.accountSigningModes[npub], "local")
        XCTAssertEqual(c.ownerNcryptsec, "ncryptsec1saved")
    }

    func testAnyOtherKeyShowsTheFirstScreen() {
        for stored in [SetupOwnerKey.Stored.other, .unreadable, .none] {
            XCTAssertNil(way(config(key: true), stored), "\(stored)")
        }
    }

    func testAReadOnlyAccountShowsTheFirstScreen() {
        XCTAssertNil(way(config(), .matches))
    }

    /// The state "Bring an account" used to leave: a key with no npub.
    func testABlankOrWrongNpubNeverMatches() {
        for bad in ["", "npub1abc"] {
            var c = config(key: true)
            c.ownerNpub = bad
            XCTAssertNil(way(c, .matches), bad)
            var signer = connected()
            signer.ownerNpub = bad
            XCTAssertNil(way(signer), bad)
        }
    }

    func testFinishedSetupIsLeftAlone() {
        var c = config(key: true)
        c.hasCompletedSetup = true
        XCTAssertNil(SetupResume.way(c, storedKey: { XCTFail("the key is not opened"); return .matches }))
    }

    func testAConnectedSignerFinishesSetup() {
        var c = connected()
        var old = AccountBunkerConfig()
        old.signerPubkey = String(repeating: "b", count: 64)
        c.accountBunkerConfigs[npub] = old
        XCTAssertEqual(SetupResume.way(c, storedKey: { XCTFail("not asked"); return .none }), .signer)
        SetupResume.finish(&c, .signer)
        XCTAssertTrue(c.hasCompletedSetup)
        XCTAssertEqual(c.signingMode, "nip46")
        XCTAssertEqual(c.accountBunkerConfigs[npub]?.signerPubkey, c.nip46SignerPubkey, "the signer that connected")
    }

    /// A saved link alone is not enough.
    func testASignerThatNeverConnectedDoesNotCount() {
        var pending = connected()
        pending.setupMode = SetupResume.signerPending
        XCTAssertNil(way(pending))
        var secretLeft = connected()
        secretLeft.nip46Secret = "once"
        XCTAssertNil(way(secretLeft))
        var noSigner = connected()
        noSigner.nip46SignerPubkey = ""
        XCTAssertNil(way(noSigner))
        // With the account's own key also saved, the key counts.
        pending.ownerNcryptsec = "ncryptsec1saved"
        XCTAssertEqual(way(pending, .matches), .key)
        SetupResume.finish(&pending, .key)
        XCTAssertEqual(pending.signingMode, "local")
    }

    /// An older build could leave account A's key beside signer B, which had
    /// not answered: A's key decides, and never B.
    func testASavedKeyGoesBeforeAnySigner() {
        var c = connected()
        c.ownerNcryptsec = "ncryptsec1saved"
        XCTAssertEqual(way(c, .matches), .key)
        XCTAssertNil(way(c, .unreadable))
        XCTAssertNil(way(c, .other))
        SetupResume.finish(&c, .key)
        XCTAssertEqual(c.activeSigningMode(), "local")
    }

    /// The other signer's link used to stay in the shared fields, and the next
    /// launch saved it as this account's own.
    func testFinishingOnAKeyLeavesNoSignerBehind() throws {
        var c = connected()
        c.setupMode = SetupResume.signerPending
        c.ownerNcryptsec = "ncryptsec1saved"
        c.nip46Secret = "once"
        c.nip46ClientSecretKey = String(repeating: "c", count: 64)
        c.nip46ClientPubkey = String(repeating: "d", count: 64)
        SetupResume.finish(&c, .key)
        for left in [c.nip46BunkerURI, c.nip46SignerPubkey, c.nip46RelayURL, c.nip46Secret, c.nip46ClientSecretKey, c.nip46ClientPubkey] {
            XCTAssertEqual(left, "")
        }
        let next = try JSONDecoder().decode(HavenConfig.self, from: JSONEncoder().encode(c))
        XCTAssertTrue(next.accountBunkerConfigs.isEmpty)
        XCTAssertEqual(next.activeSigningMode(), "local")
        XCTAssertEqual(next.ownerNcryptsec, "ncryptsec1saved")
    }

    /// Setup used to put a blank over the saved web address.
    func testASavedAddressSurvivesSetup() {
        var c = config()
        c.relayPort = 3355
        for local in ["", "127.0.0.1:9999", "localhost:3355"] {
            c.relayURL = local
            XCTAssertEqual(SetupResume.relayAddress(c), "127.0.0.1:3355", local)
        }
        c.relayURL = "relay.example.com"
        XCTAssertEqual(SetupResume.relayAddress(c), "relay.example.com")
    }
}
