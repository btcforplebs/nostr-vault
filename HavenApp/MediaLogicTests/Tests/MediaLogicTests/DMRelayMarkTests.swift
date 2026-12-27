import XCTest
@testable import MediaLogic

/// Each relay has its own DM catch-up marks (#1744).
final class DMRelayMarkTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "DMRelayMarkTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func mark(_ relay: String = "wss://one", _ kind: DMRelayMark.Kind = .wraps, account: String = "a", now: Int64 = 10_000) -> Int64 {
        DMRelayMark.mark(kind, account: account, relay: relay, in: defaults, now: now)
    }

    private func save(_ time: Int64, _ kind: DMRelayMark.Kind = .wraps, now: Int64 = 10_000) {
        DMRelayMark.save(time, kind, account: "a", relay: "wss://one", in: defaults, now: now)
    }

    func testOneRelayFinishingDoesNotMoveAnothers() {
        save(5_000)
        XCTAssertEqual(mark("wss://ONE/"), 5_000)
        XCTAssertEqual(mark("wss://two"), 0)
        XCTAssertEqual(mark(account: "b"), 0)
    }

    /// A relay can serve kind 4 and want a sign-in for gift wraps.
    func testGiftWrapsAndKind4AreMarkedApart() {
        save(5_000, .nip04)
        XCTAssertEqual(mark("wss://one", .nip04), 5_000)
        XCTAssertEqual(mark("wss://one", .wraps), 0)
    }

    /// The catch-up never asks a feed relay that isn't in your lists: a chat
    /// must not say "older messages may be missing" because of that.
    func testReadInFullDoesNotNeedTheSentCopyCatchUp() {
        func full() -> Bool { DMRelayMark.isReadInFull(account: "a", relay: "wss://one", in: defaults, now: 10_000) }
        save(5_000, .sentCopies)
        XCTAssertFalse(full())
        save(5_000, .wraps)
        XCTAssertFalse(full(), "kind 4 is still to be read")
        save(5_000, .nip04)
        XCTAssertTrue(full())
        defaults.removePersistentDomain(forName: suite)
        save(5_000, .wraps)
        save(5_000, .nip04)
        XCTAssertTrue(full(), "no catch-up")
    }

    func testAMarkNeverMovesBack() {
        save(5_000)
        save(4_000)
        XCTAssertEqual(mark(), 5_000)
    }

    /// Saved while the device clock was ahead.
    func testAMarkFromTheFutureIsNoMarkAndIsReplaced() {
        save(90_000, now: 90_000)
        XCTAssertEqual(mark(now: 10_000), 0)
        save(9_000, now: 10_000)
        XCTAssertEqual(mark(now: 90_000), 9_000)
        XCTAssertEqual(DMCatchUp.believable(90_000, now: 10_000), 0)
        XCTAssertEqual(DMCatchUp.believable(10_000, now: 10_000), 10_000)
    }

    func testUndoGoesBackToWhereTheReadStarted() {
        save(5_000)
        save(6_000)
        DMRelayMark.undo(6_000, to: 5_000, .wraps, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(mark(), 5_000)
        // Another read moved it since: left alone.
        DMRelayMark.undo(6_000, to: 0, .wraps, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(mark(), 5_000)
        DMRelayMark.undo(5_000, to: 0, .wraps, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(mark(), 0)
    }

    /// Updating: the old mark for all relays says nothing about any one.
    func testTheOldSharedMarkIsNotUsed() {
        defaults.set(5_000, forKey: DMCatchUp.key(account: "a"))
        XCTAssertEqual(mark(), 0)
        save(6_000)
        XCTAssertEqual(defaults.integer(forKey: DMCatchUp.key(account: "a")), 5_000)
    }

    /// Those were also saved after only the newest 500: each relay is read in full once more.
    func testTheFirstMarksPerRelayAreNotUsed() {
        defaults.set(["wss://one": 5_000], forKey: "\(DMCatchUp.key(account: "a")).relays.wraps")
        XCTAssertEqual(mark(), 0)
    }

    func testNoMarkReadsEverything() {
        XCTAssertNil(DMRelayMark.since(.wraps, mark: 0))
        XCTAssertNil(DMRelayMark.since(.nip04, mark: 0))
    }

    /// A wrap published right after the mark can be dated 2 days before it.
    func testWrapsAreReadFromTwoDaysBeforeTheMark() {
        XCTAssertEqual(DMRelayMark.since(.nip04, mark: 1_000_000), 1_000_000 - 3_600)
        XCTAssertEqual(DMRelayMark.since(.wraps, mark: 1_000_000), 1_000_000 - 3_600 - 172_800)
    }

    /// The saved chats were lost: every relay is read in full, this account's only.
    func testForgetAllClearsEveryMarkOfOneAccount() throws {
        let name = "forget-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for account in ["me", "other"] {
            for kind in DMRelayMark.Kind.allCases { DMRelayMark.save(100, kind, account: account, relay: "wss://r", in: defaults) }
            defaults.set(100, forKey: DMCatchUp.key(account: account))
            defaults.set(true, forKey: DMRelayMark.sentCopiesDoneKey(account: account))
        }
        DMRelayMark.forgetAll(account: "me", in: defaults)
        for kind in DMRelayMark.Kind.allCases {
            XCTAssertEqual(DMRelayMark.mark(kind, account: "me", relay: "wss://r", in: defaults), 0)
            XCTAssertEqual(DMRelayMark.mark(kind, account: "other", relay: "wss://r", in: defaults), 100)
        }
        XCTAssertEqual(defaults.integer(forKey: DMCatchUp.key(account: "me")), 0)
        XCTAssertFalse(defaults.bool(forKey: DMRelayMark.sentCopiesDoneKey(account: "me")))
        XCTAssertTrue(defaults.bool(forKey: DMRelayMark.sentCopiesDoneKey(account: "other")))
    }
}
