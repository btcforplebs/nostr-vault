import XCTest
@testable import MediaLogic

/// A group's page: what a private group hides, which messages, photos and
/// links it picks, and who comes first in People.
final class GroupPageTests: XCTestCase {
    private let ref = GroupRef(relayURL: "wss://groups.example.com", groupId: "walkers")
    private let ann = String(repeating: "a", count: 64)
    private let bo = String(repeating: "b", count: 64)
    private let cy = String(repeating: "c", count: 64)
    private let di = String(repeating: "d", count: 64)

    private func message(_ n: Int, _ text: String, from: String? = nil, tags: [[String]] = []) -> GroupMessage {
        let id = String(repeating: "0", count: 64 - String(n).count) + String(n)
        return GroupMessage(event: GroupWireEvent(id: id, pubkey: from ?? ann, createdAt: n, kind: 9,
                                                  tags: [["h", "walkers"]] + tags, content: text), ref: ref, me: di)!
    }
    private func parts(_ m: GroupMessage) -> GroupPage.Parts { GroupPage.parts(m, types: m.mediaTypes) }

    // MARK: Banner

    func testBannerIsReadAndOnlyOverHTTPS() throws {
        func info(_ banner: [[String]]) throws -> GroupInfo {
            try XCTUnwrap(GroupInfo(event: GroupWireEvent(id: "", pubkey: ann, createdAt: 1, kind: 39000,
                                                          tags: [["d", "walkers"], ["name", "Walkers"]] + banner, content: ""), ref: ref))
        }
        XCTAssertEqual(try info([["banner", "https://img.example/b.jpg"]]).bannerURL?.absoluteString, "https://img.example/b.jpg")
        XCTAssertNil(try info([["banner", "http://img.example/b.jpg"]]).bannerURL)
        XCTAssertNil(try info([]).bannerURL)
    }

    func testAnAdminsEditKeepsTheBanner() {
        let details = GroupAdmin.Details(name: "New", about: "", picture: "", closed: false)
        let tags = GroupAdmin.editTags(ref, details: details, current: [["d", "walkers"], ["banner", "https://img.example/b.jpg"]])
        XCTAssertEqual(tags?.contains(["banner", "https://img.example/b.jpg"]), true)
    }

    // MARK: Private groups

    func testOnlyAPrivateGroupYouAreNotInIsLocked() {
        XCTAssertTrue(GroupPage.isLocked(isMember: false, isPrivate: true))
        XCTAssertFalse(GroupPage.isLocked(isMember: true, isPrivate: true))
        XCTAssertFalse(GroupPage.isLocked(isMember: false, isPrivate: false))
    }

    func testChatIsReadOnlyWhileTheOpenPageKnowsItIsPublic() {
        XCTAssertTrue(GroupPage.readsChat(isMember: false, isPrivate: false, open: true))
        XCTAssertFalse(GroupPage.readsChat(isMember: false, isPrivate: false, open: false))
        XCTAssertFalse(GroupPage.readsChat(isMember: false, isPrivate: true, open: true))
        XCTAssertFalse(GroupPage.readsChat(isMember: false, isPrivate: nil, open: true))
    }

    // MARK: Activity

    func testNewestThreeShowAndNewerOutsidersWaitBehindReveal() {
        let all = (1...7).map { message($0, "m\($0)", from: [2, 5, 7].contains($0) ? bo : $0 == 6 ? cy : ann) }
        let page = GroupPage.activity(all) { m in m.senderPubkey == self.bo ? .outside : m.senderPubkey == self.cy ? .blocked : .shown }
        XCTAssertEqual(page.rows.map(\.content), ["m4", "m3", "m1"])
        XCTAssertEqual(page.held.map(\.content), ["m7", "m5", "m2"])
        let open = GroupPage.activity(all) { m in m.senderPubkey == self.cy ? .blocked : .shown }
        XCTAssertEqual(open.rows.map(\.content), ["m7", "m5", "m4"])
        XCTAssertTrue(open.held.isEmpty)
    }

    func testHeldLabel() {
        let photo = message(1, "look https://img.example/a.jpg")
        XCTAssertEqual(GroupPage.heldLabel([photo], parts: parts), "Photo and message from outside your web")
        XCTAssertEqual(GroupPage.heldLabel([photo, message(2, "x")], parts: parts), "2 messages from outside your web")
    }

    // MARK: Photos and links

    func testMediaIsNewestFirstAndOnce() {
        let all = [message(1, "https://img.example/a.jpg"), message(2, "https://img.example/b.mp4"),
                   message(3, "again https://img.example/a.jpg")]
        let media = GroupPage.media(all, parts: parts)
        XCTAssertEqual(media.map(\.url.lastPathComponent), ["a.jpg", "b.mp4"])
        XCTAssertEqual(media.map(\.isVideo), [false, true])
    }

    func testLinksLeaveOutPhotosAndUnnamedBlobs() {
        let blob = "https://blob.example/" + String(repeating: "e", count: 64)
        let all = [message(1, "map: https://www.trail.example/loop/, ok"), message(2, "https://img.example/a.jpg \(blob)"),
                   message(3, "https://weather.example/sunday"), message(4, "https://weather.example/sunday")]
        let links = GroupPage.links(all, parts: parts)
        XCTAssertEqual(links.map { GroupPage.shortLink($0.url) }, ["weather.example/sunday", "trail.example/loop"])
        XCTAssertEqual(links.first?.createdAt, 4)
        XCTAssertEqual(GroupPage.links(all, limit: 1, parts: parts).count, 1)
    }

    // MARK: People

    func testAdminsThenFollowsThenOthersEachOnce() {
        func person(_ key: String, _ roles: [String] = []) -> GroupMember { GroupMember(pubkey: key, roles: roles) }
        let people = GroupPage.people(admins: [person(ann, ["king"])], members: [bo, cy, ann, di].map { person($0) },
                                      follows: [di, ann, di, String(repeating: "f", count: 64)])
        XCTAssertEqual(people.admins.map(\.pubkey), [ann])
        XCTAssertEqual(people.follows.map(\.pubkey), [di])
        XCTAssertEqual(people.others.map(\.pubkey), [bo, cy])
        XCTAssertEqual(people.count, 4)
        XCTAssertEqual(GroupPage.people(admins: nil, members: nil, follows: [di]).count, 0)
    }

    func testFollowsLine() {
        XCTAssertEqual(GroupPage.followsLine(["Ann"], total: 1), "Ann, who you follow, is in it")
        XCTAssertEqual(GroupPage.followsLine(["Ann", "Bo"], total: 2), "Ann and Bo, who you follow, are in it")
        XCTAssertEqual(GroupPage.followsLine(["Ann", "Bo"], total: 5), "Ann, Bo and 3 more you follow are in it")
    }

    // MARK: Unread

    func testNewCountIsOthersMessagesSinceYouLooked() {
        let all = [message(1, "a"), message(2, "b"), message(3, "c"), message(4, "mine", from: di)]
        XCTAssertEqual(GroupUnreadRule.newCount(all, seen: 1), 2)
        XCTAssertEqual(GroupUnreadRule.newCount(all, seen: nil), 0)
    }
}
