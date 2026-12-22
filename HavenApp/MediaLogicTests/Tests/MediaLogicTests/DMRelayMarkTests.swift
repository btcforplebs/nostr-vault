import XCTest
@testable import MediaLogic

/// Each relay has its own DM catch-up mark (#1744).
final class DMRelayMarkTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "DMRelayMarkTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testOneRelayFinishingDoesNotMoveAnothers() {
        DMRelayMark.save(5_000, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(DMRelayMark.mark(account: "a", relay: "wss://ONE/", in: defaults), 5_000)
        XCTAssertEqual(DMRelayMark.mark(account: "a", relay: "wss://two", in: defaults), 0)
        XCTAssertEqual(DMRelayMark.mark(account: "b", relay: "wss://one", in: defaults), 0)
    }

    func testAMarkNeverMovesBack() {
        DMRelayMark.save(5_000, account: "a", relay: "wss://one", in: defaults)
        DMRelayMark.save(4_000, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(DMRelayMark.mark(account: "a", relay: "wss://one", in: defaults), 5_000)
    }

    /// Updating: the old mark for all relays says nothing about any one.
    func testTheOldSharedMarkIsNotUsed() {
        defaults.set(5_000, forKey: DMCatchUp.key(account: "a"))
        XCTAssertEqual(DMRelayMark.mark(account: "a", relay: "wss://one", in: defaults), 0)
        DMRelayMark.save(6_000, account: "a", relay: "wss://one", in: defaults)
        XCTAssertEqual(defaults.integer(forKey: DMCatchUp.key(account: "a")), 5_000)
    }

    func testNoMarkReadsEverything() {
        XCTAssertNil(DMRelayMark.since(mark: 0))
    }

    /// A wrap published right after the mark can be dated 2 days before it.
    func testWrapsAreReadFromTwoDaysBeforeTheMark() {
        let since = DMRelayMark.since(mark: 1_000_000)
        XCTAssertEqual(since?.nip04, 1_000_000 - 3_600)
        XCTAssertEqual(since?.wraps, 1_000_000 - 3_600 - 172_800)
    }

    func testAReadIsDoneOnceWhenEveryREQIsAnswered() {
        var read = DMRelayRead(startedAt: 1, subIds: ["a", "b", "c"])
        XCTAssertFalse(read.finished(by: "a"))
        XCTAssertFalse(read.finished(by: "a"))
        XCTAssertFalse(read.finished(by: "an earlier read's"))
        XCTAssertFalse(read.finished(by: "b"))
        XCTAssertTrue(read.finished(by: "c"))
        XCTAssertFalse(read.finished(by: "c"))
    }
}
