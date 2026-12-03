import XCTest
@testable import MediaLogic

/// Plan §4: a NIP-17 message to several people files under one conversation
/// keyed by everyone in it, not under the sender's one-to-one thread.
final class DMRoomTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let alice = String(repeating: "b", count: 64)
    private let bob = String(repeating: "c", count: 64)
    private let carol = String(repeating: "d", count: 64)

    func testOneToOneKeepsThePubkeyAsId() {
        XCTAssertEqual(DMRoom.id(sender: alice, pTags: [me], me: me), alice)
        // Your own copy of a message to Alice.
        XCTAssertEqual(DMRoom.id(sender: me, pTags: [alice], me: me), alice)
        XCTAssertFalse(DMRoom.isRoom(alice))
        XCTAssertEqual(DMRoom.members(alice), [alice])
    }

    func testEveryoneButMeSortedOnce() {
        let fromAlice = DMRoom.id(sender: alice, pTags: [me, carol, bob, bob], me: me)
        XCTAssertEqual(fromAlice, "room:\(alice),\(bob),\(carol)")
        // Bob's reply to the same people, and my own copy, land in the same room.
        XCTAssertEqual(DMRoom.id(sender: bob, pTags: [alice, carol, me], me: me), fromAlice)
        XCTAssertEqual(DMRoom.id(sender: me, pTags: [carol, alice, bob], me: me), fromAlice)
        XCTAssertTrue(DMRoom.isRoom(fromAlice))
        XCTAssertEqual(DMRoom.members(fromAlice), [alice, bob, carol])
    }

    func testCaseAndJunkPTags() {
        let id = DMRoom.id(sender: alice.uppercased(), pTags: [me.uppercased(), bob, "nope", "", String(repeating: "z", count: 64)], me: me)
        XCTAssertEqual(id, "room:\(alice),\(bob)")
    }

    func testNoteToSelf() {
        XCTAssertEqual(DMRoom.id(sender: me, pTags: [me], me: me), me)
        XCTAssertEqual(DMRoom.id(sender: me, pTags: [], me: me), me)
    }

    func testRoomHiddenOnlyWhenEveryoneElseIsBlocked() {
        let room = "room:\(alice),\(bob)"
        XCTAssertFalse(DMRoom.isBlocked(room, in: [alice]))
        XCTAssertTrue(DMRoom.isBlocked(room, in: [alice, bob]))
        XCTAssertTrue(DMRoom.isBlocked(alice, in: [alice]))
        XCTAssertEqual(BlockedPeople.visibleConversations([room, alice, bob], blocked: [alice]) { $0 }, [room, bob])
    }

    func testRoomIsInboxWhenAnyMemberIsTrusted() {
        let room = "room:\(alice),\(bob)"
        XCTAssertTrue(DMTrust.isInbox(counterparty: room, youWrote: false, trusted: [bob], own: [me]))
        XCTAssertFalse(DMTrust.isInbox(counterparty: room, youWrote: false, trusted: [carol], own: [me]))
        XCTAssertTrue(DMTrust.isInbox(counterparty: alice, youWrote: false, trusted: [alice], own: [me]))
        XCTAssertFalse(DMTrust.isInbox(counterparty: alice, youWrote: false, trusted: [bob], own: [me]))
    }
}
