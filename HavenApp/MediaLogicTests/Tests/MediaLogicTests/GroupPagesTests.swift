import XCTest
@testable import MediaLogic

/// The group screens: closing a join, one invite pasted after another, a
/// warning that ends with its cause, and the voice room of a group you left.
@MainActor
final class GroupPagesTests: XCTestCase {
    private func ref(_ id: String) -> GroupRef { GroupRef(relayURL: "wss://groups.example.com", groupId: id) }

    // MARK: Join

    func testClosingWhileTheInviteIsClaimedNeverJoins() async {
        let attempt = GroupJoinAttempt()
        var joined = false
        let outcome = await attempt.run(claim: { attempt.cancel(); return nil }, join: { joined = true; return 1 })
        XCTAssertFalse(joined)
        guard case .cancelled = outcome else { return XCTFail("\(outcome)") }
    }

    func testAClosedScreenDoesNotReportARefusedInvite() async {
        let attempt = GroupJoinAttempt()
        let outcome = await attempt.run(claim: { attempt.cancel(); return "no" }, join: { 1 })
        guard case .cancelled = outcome else { return XCTFail("\(outcome)") }
    }

    func testJoinGoesOnAfterTheInviteAndStopsWhenItIsRefused() async {
        var joins = 0
        let taken = await GroupJoinAttempt().run(claim: { nil }, join: { joins += 1; return joins })
        guard case .answered(1) = taken else { return XCTFail("\(taken)") }
        let plain = await GroupJoinAttempt().run(claim: nil, join: { joins += 1; return joins })
        guard case .answered(2) = plain else { return XCTFail("\(plain)") }
        let refused = await GroupJoinAttempt().run(claim: { "used up" }, join: { joins += 1; return joins })
        guard case .inviteRefused("used up") = refused else { return XCTFail("\(refused)") }
        XCTAssertEqual(joins, 2)
    }

    // MARK: Invite code

    func testASecondInviteBringsItsOwnCode() {
        var field = GroupLink.codeField(current: "", filled: nil, linkCode: "FIRST")
        XCTAssertEqual(field.code, "FIRST")
        field = GroupLink.codeField(current: field.code, filled: field.filled, linkCode: "SECOND")
        XCTAssertEqual(field.code, "SECOND")
        field = GroupLink.codeField(current: field.code, filled: field.filled, linkCode: nil)
        XCTAssertEqual(field.code, "", "a link with no code doesn't keep the last one's")
    }

    func testATypedCodeStays() {
        XCTAssertEqual(GroupLink.codeField(current: "MINE", filled: nil, linkCode: "LINK").code, "MINE")
        let edited = GroupLink.codeField(current: "FIRST2", filled: "FIRST", linkCode: "SECOND")
        XCTAssertEqual(edited.code, "FIRST2")
        XCTAssertNil(edited.filled)
    }

    // MARK: Warning

    func testAWarningEndsOnlyWithTheRequestThatWasRefused() {
        XCTAssertTrue(GroupSubRole.recovers(refused: .content, answered: .content))
        XCTAssertFalse(GroupSubRole.recovers(refused: .content, answered: .metadata))
        XCTAssertFalse(GroupSubRole.recovers(refused: nil, answered: .content))
    }

    // MARK: Voice room

    func testLeavingTheGroupLeavesItsRoom() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(ref("a"))
        XCTAssertTrue(s.lostGroup(before: [ref("a"), ref("b")], after: [ref("b")]), "still joining counts too")
        s.connected(attempt: n, canPublish: true)
        XCTAssertTrue(s.lostGroup(before: [ref("a")], after: []))
        XCTAssertFalse(s.lostGroup(before: [ref("a"), ref("b")], after: [ref("a")]), "another group")
        XCTAssertFalse(s.lostGroup(before: [ref("b")], after: []), "listening without being a member")
        s.left()
        XCTAssertFalse(s.lostGroup(before: [ref("a")], after: []))
    }

    // MARK: Wiring

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testTheScreensUseTheseRules() throws {
        for path in ["Views/Groups/GroupJoinSheet.swift", "Views/Groups/GroupPreviewView.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("attempt?.cancel()"), path)
            XCTAssertTrue(text.contains("await attempt.run("), path)
        }
        XCTAssertTrue(try source("Views/Groups/GroupJoinSheet.swift").contains("GroupLink.codeField("))
        let create = try source("Views/Groups/GroupCreateSheet.swift")
        XCTAssertTrue(create.contains("Button(\"Cancel\") { dismiss() }.disabled(creating)"))
        XCTAssertTrue(create.contains(".interactiveDismissDisabled(creating)"))
        let voice = try source("Services/Groups/GroupVoiceService.swift")
        XCTAssertTrue(voice.contains("session.lostGroup("))
        XCTAssertTrue(voice.contains("Microphone access is off."))
        let service = try source("Services/Groups/GroupService.swift")
        XCTAssertTrue(service.contains("states[ref]?.problemRole = role"))
        XCTAssertTrue(service.contains("SubRole.recovers(refused: state.problemRole, answered: role)"))
    }
}
