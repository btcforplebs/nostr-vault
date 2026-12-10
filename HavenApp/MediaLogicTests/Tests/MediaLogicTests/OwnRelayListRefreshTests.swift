import XCTest
@testable import MediaLogic

/// A follow with no own write relays cached looks the relay list up first
/// (Logen 2026-12-10, beaaaac2): only a list confirmed missing refuses it.
final class OwnRelayListRefreshTests: XCTestCase {
    private let dead: (String) -> Bool = { $0.contains("127.0.0.1") || $0.contains("nos.lol") }

    func testFoundListWithWriteRelaysIsTaken() {
        let write = ["wss://relay.btcforplebs.com", "wss://relay.nos.social"]
        XCTAssertEqual(OwnRelayListRefresh.outcome(write: write, confirmedNone: false, unusable: dead), .found(write: write))
    }

    func testListWithOnlyUnusableWriteRelaysIsNone() {
        XCTAssertEqual(OwnRelayListRefresh.outcome(write: ["ws://127.0.0.1:4869", "wss://nos.lol"], confirmedNone: false,
                                                   unusable: dead), .none)
        XCTAssertEqual(OwnRelayListRefresh.outcome(write: [], confirmedNone: false, unusable: dead), .none)
    }

    func testNoListAndEveryRelayAnsweredIsNone() {
        XCTAssertEqual(OwnRelayListRefresh.outcome(write: nil, confirmedNone: true, unusable: dead), .none)
    }

    /// The bug: no answer used to be treated as "no relay list".
    func testNoListAndNotEveryRelayAnsweredWaits() {
        XCTAssertEqual(OwnRelayListRefresh.outcome(write: nil, confirmedNone: false, unusable: dead), .unknown)
    }

    func testOwnAccountWithoutWriteRelaysIsFetchedAgain() {
        XCTAssertTrue(OwnRelayListRefresh.needsFetch(hasInbox: true, hasDM: true, hasOutbox: false, ownAccount: true))
        XCTAssertFalse(OwnRelayListRefresh.needsFetch(hasInbox: true, hasDM: true, hasOutbox: true, ownAccount: true))
    }

    func testOtherPeopleKeepTheOldRule() {
        XCTAssertFalse(OwnRelayListRefresh.needsFetch(hasInbox: true, hasDM: true, hasOutbox: false, ownAccount: false))
        XCTAssertTrue(OwnRelayListRefresh.needsFetch(hasInbox: false, hasDM: true, hasOutbox: true, ownAccount: false))
        XCTAssertTrue(OwnRelayListRefresh.needsFetch(hasInbox: true, hasDM: false, hasOutbox: true, ownAccount: false))
    }
}
