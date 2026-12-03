import XCTest
@testable import MediaLogic

/// Group create and admin tools: a 9002 replaces every field on relay29,
/// so edits carry the current 39000; 9005s only count from the relay or an admin.
final class GroupAdminTests: XCTestCase {
    private let ref = GroupRef(relayURL: "wss://gang.nostrvault.app", groupId: "abc123def456")
    private let relayKey = String(repeating: "a", count: 64)
    private let admin = String(repeating: "b", count: 64)
    private let stranger = String(repeating: "c", count: 64)

    func testNewIdsAreTwelveLowercaseAlnum() {
        for _ in 0..<50 {
            let id = GroupAdmin.newGroupId()
            XCTAssertEqual(id.count, 12)
            XCTAssertTrue(GroupRef.isValidId(id))
            XCTAssertTrue(id.allSatisfy { $0.isLowercase || $0.isNumber })
        }
    }

    func testInviteCodesAvoidLookAlikes() {
        for _ in 0..<50 {
            let code = GroupAdmin.newInviteCode()
            XCTAssertEqual(code.count, 10)
            XCTAssertFalse(code.contains { "0o1li".contains($0) })
        }
    }

    func testCreateEditSendsEveryFieldAndPublic() {
        let details = GroupAdmin.Details(name: " Gang ", about: "", picture: "", closed: true)
        XCTAssertEqual(GroupAdmin.editTags(ref, details: details, current: nil), [
            ["h", "abc123def456"], ["name", "Gang"], ["about", ""], ["picture", ""], ["closed"], ["public"],
        ])
    }

    func testEditKeepsOtherFieldsAndReplacesChangedOnes() {
        let current: [[String]] = [["d", "abc123def456"], ["name", "Old"], ["about", "a"], ["picture", "https://x/p.png"],
                                   ["public"], ["closed"], ["livekit"], ["supported_kinds", "9"]]
        let details = GroupAdmin.Details(name: "New", about: "b", picture: "", closed: false)
        XCTAssertEqual(GroupAdmin.editTags(ref, details: details, current: current), [
            ["h", "abc123def456"], ["name", "New"], ["about", "b"], ["picture", ""], ["open"],
            ["public"], ["livekit"], ["supported_kinds", "9"],
        ])
    }

    func testEditRefusesAnotherGroupsMetadata() {
        let details = GroupAdmin.Details(name: "x", about: "", picture: "", closed: false)
        XCTAssertNil(GroupAdmin.editTags(ref, details: details, current: [["d", "other"]]))
    }

    func testActionTags() {
        XCTAssertEqual(GroupAdmin.createTags(ref), [["h", "abc123def456"]])
        XCTAssertEqual(GroupAdmin.removeMemberTags(ref, member: admin.uppercased()), [["h", "abc123def456"], ["p", admin]])
        XCTAssertEqual(GroupAdmin.deleteMessageTags(ref, messageId: "E1"), [["h", "abc123def456"], ["e", "e1"]])
        XCTAssertEqual(GroupAdmin.inviteTags(ref, code: "k3y"), [["h", "abc123def456"], ["code", "k3y"]])
        XCTAssertEqual(GroupAdmin.deleteGroupTags(ref), [["h", "abc123def456"]])
    }

    func testInviteLinkMatchesAndroid() {
        XCTAssertEqual(GroupAdmin.inviteLink(ref: ref, code: "k3y"),
                       "nostrvault://group?ref=gang.nostrvault.app%27abc123def456&code=k3y")
    }

    func testDeletesCountOnlyFromRelayOrAdmin() {
        let admins = [GroupMember(pubkey: admin, roles: ["admin"])]
        func del(_ by: String, h: String = "abc123def456") -> GroupWireEvent {
            GroupWireEvent(id: String(repeating: "d", count: 64), pubkey: by, createdAt: 1, kind: 9005,
                           tags: [["h", h], ["e", "m1"]], content: "")
        }
        XCTAssertEqual(GroupAdmin.deletedIds(by: del(admin), ref: ref, admins: admins, relayKey: .unknown), ["m1"])
        XCTAssertEqual(GroupAdmin.deletedIds(by: del(relayKey), ref: ref, admins: nil, relayKey: .known(relayKey)), ["m1"])
        XCTAssertEqual(GroupAdmin.deletedIds(by: del(stranger), ref: ref, admins: admins, relayKey: .known(relayKey)), [])
        XCTAssertEqual(GroupAdmin.deletedIds(by: del(admin, h: "other"), ref: ref, admins: admins, relayKey: .unknown), [])
    }

    func testTimelineRemoveKeepsDeletedOut() {
        var timeline = GroupTimeline()
        let event = GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: stranger, createdAt: 5, kind: 9,
                                   tags: [["h", "abc123def456"]], content: "hi")
        let message = GroupMessage(event: event, ref: ref, me: admin)!
        timeline.insert(message)
        timeline.remove([message.id])
        XCTAssertTrue(timeline.messages.isEmpty)
        XCTAssertFalse(timeline.insert(message))
    }
}

/// Tom's pyramid findings (nv-parity 3f78aabd): same-second ties, stale
/// 39000 copies, and `duplicate:` on a create.
final class GroupAdminTimingTests: XCTestCase {
    func testNextAdminEventTakesALaterSecond() {
        XCTAssertEqual(GroupAdmin.nextAdminSecond(now: 100.2, lastAdminSecond: nil), 100)
        XCTAssertEqual(GroupAdmin.nextAdminSecond(now: 100.2, lastAdminSecond: 100), 101)
        XCTAssertEqual(GroupAdmin.nextAdminSecond(now: 105.0, lastAdminSecond: 100), 105)
        // Two calls waiting together: the second takes the slot after the first's.
        let first = GroupAdmin.nextAdminSecond(now: 100.2, lastAdminSecond: 100)
        XCTAssertEqual(GroupAdmin.nextAdminSecond(now: 100.3, lastAdminSecond: first), 102)
    }

    func testModerationKinds() {
        XCTAssertTrue(GroupAdmin.isModerationKind(9002))
        XCTAssertTrue(GroupAdmin.isModerationKind(9007))
        XCTAssertFalse(GroupAdmin.isModerationKind(9021))
        XCTAssertFalse(GroupAdmin.isModerationKind(9))
    }

    func testOlderMetadataNeverReplacesNewer() {
        XCTAssertTrue(GroupAdmin.isNewerMetadata(200, than: 0))
        XCTAssertTrue(GroupAdmin.isNewerMetadata(200, than: 200))
        XCTAssertFalse(GroupAdmin.isNewerMetadata(199, than: 200))
    }

    func testDuplicateOnCreateIsAFailure() {
        let id = String(repeating: "a", count: 64)
        var create = GroupSend(eventId: id, duplicateIsSent: false)
        XCTAssertEqual(create.record(.ok(eventId: id, accepted: false, message: "duplicate: group already exists")),
                       .failed("Group already exists"))
        var send = GroupSend(eventId: id)
        XCTAssertEqual(send.record(.ok(eventId: id, accepted: false, message: "duplicate: already have this event")), .sent)
    }
}
