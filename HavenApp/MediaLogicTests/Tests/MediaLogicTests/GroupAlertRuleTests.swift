import XCTest
@testable import MediaLogic

/// Group chats get DM-style notices, named for the group, never "DM"
/// (Logen 2026-12-06), and light the Messages dot.
final class GroupAlertRuleTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let them = String(repeating: "b", count: 64)
    private let other = String(repeating: "c", count: 64)

    private func arrival(sender: String? = nil, at time: Int = 200, mine: Bool = false, live: Bool = true,
                         seen: Int? = 100, blocked: Set<String> = [], onScreen: Bool = false) -> GroupAlertRule.Arrival {
        GroupAlertRule.arrival(sender: sender ?? them, createdAt: time, isFromMe: mine, live: live, seen: seen,
                               ownAccounts: [me, other], blocked: blocked, onScreen: onScreen)
    }

    // MARK: - When

    func testNewMessageFromSomeoneElseAlerts() {
        XCTAssertEqual(arrival(), .alert)
    }

    func testOpenGroupOnlyPings() {
        XCTAssertEqual(arrival(onScreen: true), .ping)
    }

    func testHistoryBeforeEOSENeverAlerts() {
        XCTAssertEqual(arrival(live: false), .none)
    }

    func testNoSeenMarkYetNeverAlerts() {
        XCTAssertEqual(arrival(seen: nil), .none)
    }

    func testAlreadySeenNeverAlerts() {
        XCTAssertEqual(arrival(at: 100, seen: 100), .none)
        XCTAssertEqual(arrival(at: 90, seen: 100), .none)
    }

    func testOwnMessagesAndOwnAccountsNeverAlert() {
        XCTAssertEqual(arrival(mine: true), .none)
        XCTAssertEqual(arrival(sender: other), .none)
        XCTAssertEqual(arrival(sender: other.uppercased()), .none)
    }

    func testBlockedSenderNeverAlertsNotEvenAPing() {
        XCTAssertEqual(arrival(blocked: [them]), .none)
        XCTAssertEqual(arrival(blocked: [them], onScreen: true), .none)
    }

    // MARK: - What it says

    func testTitleIsTheGroupNameNeverDM() {
        XCTAssertEqual(GroupAlertRule.title(groupName: "Bitcoin Chat"), "Bitcoin Chat")
        XCTAssertEqual(GroupAlertRule.title(groupName: "  "), "Group chat")
        XCTAssertEqual(GroupAlertRule.title(groupName: nil), "Group chat")
        XCTAssertFalse(GroupAlertRule.title(groupName: nil).contains("DM"))
    }

    func testBodyShowsTextOnlyWhenAsked() {
        XCTAssertEqual(GroupAlertRule.body(senderName: "Alice", text: "see you there", showsText: true),
                       "Alice: see you there")
        XCTAssertEqual(GroupAlertRule.body(senderName: "Alice", text: "see you there", showsText: false),
                       "New message from Alice")
        XCTAssertEqual(GroupAlertRule.body(senderName: nil, text: "hi", showsText: true), "hi")
        XCTAssertEqual(GroupAlertRule.body(senderName: nil, text: "", showsText: true), "New message")
    }

    func testAGroupNoticeIsNotADMToTheFiledAndSystemPaths() {
        let title = GroupAlertRule.title(groupName: "Bitcoin Chat")
        XCTAssertEqual(NotificationPolicy.filedPillTitle(type: GroupAlertRule.type, title: title), "Bitcoin Chat")
        XCTAssertEqual(NotificationPolicy.systemAlertTitle(type: GroupAlertRule.type, name: "Alice", title: title),
                       "Bitcoin Chat")
        XCTAssertEqual(NotificationPolicy.systemAlertBody(type: GroupAlertRule.type, body: "New message from Alice"),
                       "New message from Alice")
    }

    // MARK: - The return pill

    func testReturnPillNamesTheGroupNotDM() {
        var s = ReturnSummary()
        s.add(type: GroupAlertRule.type, key: "g1", group: "Bitcoin Chat")
        s.add(type: GroupAlertRule.type, key: "g2", group: "Bitcoin Chat")
        XCTAssertEqual(s.text, "2 in Bitcoin Chat")
        XCTAssertEqual(s.total, 2)
        XCTAssertFalse(s.text.contains("DM"))
    }

    func testReturnPillListsGroupsRightAfterDMs() {
        var s = ReturnSummary()
        s.add(type: "zap", key: "z")
        s.add(type: GroupAlertRule.type, key: "g1", group: "Study")
        s.add(type: "dm", key: "d")
        s.add(type: GroupAlertRule.type, key: "g2", group: "Bitcoin Chat")
        s.add(type: "reaction", key: "r")
        XCTAssertEqual(s.spokenText, "1 zap, 1 DM, 1 in Study, 1 in Bitcoin Chat, 1 reaction")
        XCTAssertEqual(s.text, "1 zap · 1 DM · 1 in Study · +2 more")
    }

    func testOneGroupMessageCountsOnce() {
        var s = ReturnSummary()
        XCTAssertTrue(s.add(type: GroupAlertRule.type, key: "g", group: "Study"))
        XCTAssertFalse(s.add(type: GroupAlertRule.type, key: "g", group: "Study"))
        XCTAssertEqual(s.text, "1 in Study")
    }

    // MARK: - The Messages dot

    func testMessagesDotIsDMOrGroupUnread() {
        XCTAssertFalse(MessagesDot.isShown(dmUnread: 0, groupUnread: false))
        XCTAssertTrue(MessagesDot.isShown(dmUnread: 2, groupUnread: false))
        XCTAssertTrue(MessagesDot.isShown(dmUnread: 0, groupUnread: true))
    }

    func testFoldedAvatarDotIsVaultNewsOrMessages() {
        XCTAssertFalse(MessagesDot.foldedAvatarShown(vaultNews: false, messagesUnread: false))
        XCTAssertTrue(MessagesDot.foldedAvatarShown(vaultNews: true, messagesUnread: false))
        XCTAssertTrue(MessagesDot.foldedAvatarShown(vaultNews: false, messagesUnread: true))
    }
}
