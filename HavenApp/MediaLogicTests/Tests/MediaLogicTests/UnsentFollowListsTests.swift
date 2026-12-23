import XCTest
@testable import MediaLogic

/// Each account's follow list that no relay took yet: built on by the next
/// edit, and only ever its own account's.
@MainActor
final class UnsentFollowListsTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)

    private func list(_ id: String, at date: Int64 = 200, by pubkey: String? = nil, kind: Int = 3) -> UnsentList {
        UnsentList(NostrEvent(id: id, pubkey: pubkey ?? me, created_at: date, kind: kind, tags: [["p", "ann"]], content: "", sig: "s"), on: nil)
    }

    func testAnOlderOnesLateYesLeavesTheNewerWaiting() {
        let lists = UnsentFollowLists()
        lists.save(list("one"), for: me)
        lists.save(list("two", at: 300), for: me)
        lists.taken("one", for: me)
        XCTAssertEqual(lists.list(for: me)?.event.id, "two")
    }

    func testEachAccountHasItsOwn() {
        let lists = UnsentFollowLists()
        lists.save(list("mine"), for: me)
        XCTAssertNil(lists.list(for: other))
        XCTAssertFalse(lists.save(list("mine"), for: other), "never kept as another account's")
        XCTAssertFalse(lists.save(list("mutes", kind: 10000), for: me))
    }

    func testOneAnotherDeviceReplacedIsNeverSentOrBuiltOn() {
        let one = list("one")
        let lists = UnsentFollowLists()
        lists.save(one, for: me)
        lists.setAside(one, for: me)
        XCTAssertNil(lists.list(for: me))
        XCTAssertTrue(lists.isReplaced(one.event, by: nil, for: me), "the vault may still call it the newest")
        XCTAssertFalse(lists.isReplaced(list("two").event, by: nil, for: me))
        lists.save(list("two", at: 300), for: me)
        XCTAssertEqual(lists.list(for: me)?.event.id, "two")
    }

    // MARK: - Where the app uses it

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent("HavenApp/" + path), encoding: .utf8)
    }

    /// The next follow, nuclear unfollow and restore start from it.
    func testEditsBuildOnIt() throws {
        let follow = try source("Services/Feed/FeedService+Follow.swift")
        XCTAssertTrue(follow.contains("let held = Self.heldContactList(owner, seen: lookup.event)"))
        XCTAssertTrue(follow.contains("Self.rememberContactList(event, owner: owner, on: base.event, tap: true)"))
        XCTAssertTrue(try source("Services/Nostr/NostrService+ListVersionSave.swift").contains("kind == 3 ? FeedService.heldContactList(author"))
        XCTAssertTrue(try source("Services/Nostr/NostrService+ListRestore.swift").contains("FeedService.sendNewContactList(signed, on: base)"))
        XCTAssertTrue(try source("Services/Feed/FeedService+UnsentFollowList.swift").contains("owner: event.pubkey, on: base, tap: false)"))
    }
}
