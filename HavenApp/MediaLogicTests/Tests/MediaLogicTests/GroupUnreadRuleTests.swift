import XCTest
@testable import MediaLogic

/// The Groups tab dot and the remembered Messages tab (Logen 2026-12-03).
final class GroupUnreadRuleTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let them = String(repeating: "b", count: 64)
    private let ref = try! GroupRef.make(relay: "wss://groups.example.com", groupId: "study").get()

    private func message(_ id: Int, at time: Int, mine: Bool) -> GroupMessage {
        let event = GroupWireEvent(id: String(format: "%064x", id), pubkey: mine ? me : them, createdAt: time,
                                   kind: GroupKinds.chat, tags: [["h", "study"]], content: "hi")
        return GroupMessage(event: event, ref: ref, me: me)!
    }

    func testNoRecordIsNotUnreadSoAnUpdateLightsNothing() {
        XCTAssertFalse(GroupUnreadRule.isUnread([message(1, at: 100, mine: false)], seen: nil))
    }

    func testSomeoneElseWritingAfterSeenIsUnread() {
        let messages = [message(1, at: 100, mine: false), message(2, at: 200, mine: false)]
        XCTAssertTrue(GroupUnreadRule.isUnread(messages, seen: 150))
        XCTAssertFalse(GroupUnreadRule.isUnread(messages, seen: 200))
    }

    func testOwnMessagesNeverMakeAGroupUnread() {
        let messages = [message(1, at: 100, mine: false), message(2, at: 300, mine: true)]
        XCTAssertFalse(GroupUnreadRule.isUnread(messages, seen: 100))
        XCTAssertNil(GroupUnreadRule.newestFromOthers([message(3, at: 50, mine: true)]))
    }

    func testBaselineTakesHistoryAsReadAndEmptyGroupStartsAtZero() {
        let messages = [message(1, at: 100, mine: false), message(2, at: 250, mine: true)]
        XCTAssertEqual(GroupUnreadRule.baseline(messages), 250)
        XCTAssertEqual(GroupUnreadRule.baseline([]), 0)
        // The first message to reach an empty group after the baseline is unread.
        XCTAssertTrue(GroupUnreadRule.isUnread([message(3, at: 10, mine: false)], seen: 0))
    }

    func testOpeningMarksEverythingShownAndNeverMovesBack() {
        XCTAssertEqual(GroupUnreadRule.opened([message(1, at: 100, mine: false)], seen: nil), 100)
        XCTAssertEqual(GroupUnreadRule.opened([message(1, at: 100, mine: false)], seen: 400), 400)
        XCTAssertEqual(GroupUnreadRule.opened([], seen: nil), 0)
    }

    func testRememberedTabFallsBackToDirect() {
        XCTAssertEqual(MessagesTab.restored("groups"), .groups)
        XCTAssertEqual(MessagesTab.restored("direct"), .direct)
        XCTAssertEqual(MessagesTab.restored(""), .direct)
        XCTAssertEqual(MessagesTab.restored("search"), .direct)
    }
}
