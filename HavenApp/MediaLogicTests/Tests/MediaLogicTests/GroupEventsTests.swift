import XCTest
@testable import MediaLogic

/// The shared NIP-29 fixture (Fixtures/Groups/nip29_events.json) read the
/// way the Apple app reads it. Android and web parsers test the same file.
final class GroupEventsTests: XCTestCase {
    private var fx: [String: Any] = [:]
    private var ref: GroupRef!
    private var me = ""

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "nip29_events", withExtension: "json", subdirectory: "Fixtures/Groups"))
        fx = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        ref = try GroupRef.make(relay: fx["relay"] as! String, groupId: fx["group"] as! String).get()
        me = fx["me"] as! String
    }

    private func event(_ name: String) throws -> GroupWireEvent {
        try XCTUnwrap(GroupWireEvent(json: try XCTUnwrap(fx[name] as? [String: Any])))
    }

    func testMetadataNameAboutPictureAndFlags() throws {
        let info = try XCTUnwrap(GroupInfo(event: try event("metadata"), ref: ref))
        XCTAssertEqual(info.name, "Study Group")
        XCTAssertEqual(info.about, "ask, share, learn")
        XCTAssertEqual(info.pictureURL?.host, "img.example.com")
        XCTAssertFalse(info.isPrivate)
        XCTAssertFalse(info.isClosed)
        let other = try XCTUnwrap(GroupRef.make(relay: "wss://groups.example.com", groupId: "another").get())
        XCTAssertNil(GroupInfo(event: try event("metadata"), ref: other))
    }

    func testAdminsKeepEveryRoleAndSkipJunk() throws {
        let admins = try XCTUnwrap(GroupMember.list(from: try event("admins"), ref: ref))
        XCTAssertEqual(admins, [GroupMember(pubkey: String(repeating: "a", count: 64), roles: ["admin"])])
        let members = try XCTUnwrap(GroupMember.list(from: try event("members"), ref: ref))
        XCTAssertEqual(members.count, 3)
        XCTAssertTrue(members.contains { $0.pubkey == me })
        XCTAssertNil(GroupMember.list(from: try event("metadata"), ref: ref))
    }

    func testMessagesOfThisGroupOnlyInOrderOnce() throws {
        var timeline = GroupTimeline()
        for name in ["chatMine", "chatOther", "chatOtherGroup", "chatMine", "join"] {
            if let m = GroupMessage(event: try event(name), ref: ref, me: me) { timeline.insert(m) }
        }
        XCTAssertEqual(timeline.messages.map(\.content), ["welcome", "GM jumped in here"])
        XCTAssertEqual(timeline.messages.map(\.isFromMe), [false, true])
    }

    func testJoinConfirmedBy9000Or39002NamingMe() throws {
        XCTAssertTrue(GroupFrames.confirmsMember(try event("putUser"), ref: ref, member: me.uppercased()))
        XCTAssertTrue(GroupFrames.confirmsMember(try event("members"), ref: ref, member: me))
        XCTAssertFalse(GroupFrames.confirmsMember(try event("putUser"), ref: ref, member: String(repeating: "d", count: 64)))
        XCTAssertFalse(GroupFrames.confirmsMember(try event("chatMine"), ref: ref, member: me))
    }

    func testList10009NewestAndEntries() throws {
        let newest = try XCTUnwrap(GroupList10009.newest([try event("list10009Older"), try event("list10009"), try event("metadata")], author: me))
        XCTAssertEqual(newest.createdAt, 1764590082)
        let entries = GroupList10009.entries(of: newest)
        XCTAssertEqual(entries.map(\.ref.canonicalId), ["groups.example.com'studygroup1", "other.example.com'named"])
        XCTAssertEqual(entries.map(\.name), [nil, "Other"])
    }

    func testList10009TieGoesToLowerId() {
        let a = GroupWireEvent(id: String(repeating: "2", count: 64), pubkey: me, createdAt: 5, kind: 10009, tags: [], content: "")
        let b = GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: me, createdAt: 5, kind: 10009, tags: [], content: "")
        XCTAssertEqual(GroupList10009.newest([a, b], author: me)?.id, b.id)
        XCTAssertNil(GroupList10009.newest([a], author: String(repeating: "e", count: 64)))
    }

    func testFixtureFipsRefIsRefused() {
        XCTAssertEqual(GroupRef.parse(fx["fipsRef"] as! String), .failure(.meshRelay))
    }

    func testFiltersUseHForContentAndDForMetadata() {
        XCTAssertEqual(GroupFrames.contentFilter(ref)["#h"] as? [String], ["studygroup1"])
        XCTAssertNil(GroupFrames.contentFilter(ref)["#d"])
        XCTAssertEqual(GroupFrames.metadataFilter(ref)["#d"] as? [String], ["studygroup1"])
        // relay29 refuses a filter mixing 39000-39003 with other kinds: 39004 goes in its own.
        XCTAssertEqual(GroupFrames.metadataFilter(ref)["kinds"] as? [Int], [39000, 39001, 39002])
        XCTAssertEqual(GroupFrames.metadataFilters(ref).map { $0["kinds"] as? [Int] }, [[39000, 39001, 39002], [39004]])
        XCTAssertEqual(GroupFrames.voiceParticipantsFilter(ref)["#d"] as? [String], ["studygroup1"])
        XCTAssertNil(GroupFrames.metadataFilter(ref)["#h"])
        XCTAssertEqual(GroupFrames.membershipFilter(ref, member: me.uppercased(), since: 7)["#p"] as? [String], [me])
    }

    func testTags() {
        XCTAssertEqual(GroupFrames.chatTags(ref), [["h", "studygroup1"]])
        XCTAssertEqual(GroupFrames.joinTags(ref, code: " "), [["h", "studygroup1"]])
        XCTAssertEqual(GroupFrames.joinTags(ref, code: "abc"), [["h", "studygroup1"], ["code", "abc"]])
        XCTAssertEqual(GroupFrames.leaveTags(ref), [["h", "studygroup1"]])
    }

    func testWireEventRejectsBadIds() {
        XCTAssertNil(GroupWireEvent(json: ["id": "x", "pubkey": me, "created_at": 1, "kind": 9, "tags": [], "content": ""]))
        XCTAssertNotNil(GroupWireEvent(json: ["id": me, "pubkey": me, "created_at": 1, "kind": 9, "tags": [["h", "g"], [1, 2]], "content": ""]))
    }

    func testMergeDropsLeavesAddsJoinsOnce() throws {
        let a = GroupList10009.Entry(ref: try GroupRef.parse("a.com'one").get(), name: nil)
        let b = GroupList10009.Entry(ref: try GroupRef.parse("b.com'two").get(), name: "Two")
        let c = GroupList10009.Entry(ref: try GroupRef.parse("c.com'three").get(), name: nil)
        XCTAssertEqual(GroupList10009.merged(remote: [a, b], joins: [b, c], leaves: [a.ref]), [b, c])
        let tags = GroupList10009.tags([b, c])
        XCTAssertEqual(tags, [["group", "two", "wss://b.com", "Two"], ["group", "three", "wss://c.com"]])
        XCTAssertEqual(GroupList10009.entries(tags: tags), [b, c])
    }
}
