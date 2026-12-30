import XCTest
@testable import MediaLogic

/// The river's buttons, and the words and rules of its + and Remove.
final class RiverActionsTests: XCTestCase {
    private typealias W = RiverEdits.Words
    private let a = "wss://a.example.com", b = "wss://b.example.com"

    private func state(read: [String], write: [String], dms: [String], defaults: [String] = []) -> RelayDraft.State {
        RelayDraft.start(RelayMatrix.Lists(read: defaults, write: [], dms: [], search: [], importing: []),
                         published: RelayDraft.Published(read: read, write: write, dms: dms, relayListKnown: true, dmListKnown: true))
    }

    private func removal(_ url: String, _ state: RelayDraft.State, followed: Bool = false, ownRelay: String = "") -> RiverEdits.Removal {
        RiverEdits.removal(of: RiverSpot(url: url, name: RelayMatrix.label(url), followed: followed), from: state,
                           ownRelay: ownRelay, ownInboxes: [])
    }

    // MARK: Buttons

    func testOnlyYourOwnRelaysCanBeEditedAndRemoved() {
        var lists = RiverMap.Lists()
        lists.read = [a]
        lists.messages = [b]
        // Read for people you follow, not by your choice.
        lists.planned = ["wss://planned.example.com"]
        let ends = RiverMap.ends(lists, follows: ["p"], posts: ["p": ["wss://planned.example.com", "wss://far.example.com"]], reads: [:])
        let actions = Dictionary(uniqueKeysWithValues: ends.sources.map { ($0.id, $0.actions) })
        XCTAssertEqual(actions[a], [.feed, .edit, .remove])
        XCTAssertEqual(actions[b], [.feed, .edit, .remove])
        XCTAssertEqual(actions["wss://planned.example.com"], [.feed, .add])
        XCTAssertEqual(actions["wss://far.example.com"], [.feed, .add])
        XCTAssertFalse(RiverAction.group.contains(.remove))
        XCTAssertEqual(RiverAction.allCases.map(\.title), ["Open in Messages", "Relay feed", "Edit", "Add", "Remove"])
    }

    func testAGroupRowKnowsItsChat() {
        let ref = GroupRef(relayURL: "wss://groups.example.com", groupId: "g")
        let relay = MessagesRelay(url: ref.relayURL, name: "Groups", icon: nil, chats: [MessagesChat(ref: ref, name: "G")])
        XCTAssertEqual(RiverMap.GroupRelay(relay, members: { _ in nil }).groups.map(\.ref), [ref])
    }

    // MARK: Remove

    func testTheQuestionNamesWhatStops() {
        let s = state(read: [a, b], write: [a, b], dms: [a, b])
        XCTAssertEqual(removal(a, s), .ask("You'll stop reading from, posting to and getting messages on a.example.com."))
        let two = state(read: [a, b], write: [a, b], dms: [b])
        XCTAssertEqual(removal(a, two), .ask("You'll stop reading from and posting to a.example.com."))
        let one = state(read: [b], write: [b], dms: [a, b])
        XCTAssertEqual(removal(a, one, followed: true), .ask("You'll stop getting messages on a.example.com. \(W.mayStay)"))
    }

    func testTheLastOfAKindStays() {
        XCTAssertEqual(removal(a, state(read: [b], write: [a], dms: [])), .refused(W.onlyPosts))
        XCTAssertEqual(removal(a, state(read: [a], write: [b], dms: [])), .refused(W.onlyRead))
        XCTAssertEqual(removal(a, state(read: [b], write: [b], dms: [a])), .refused(W.onlyMessages))
        // Your own Vault's relay counts, as My Relays counts it.
        XCTAssertEqual(removal(a, state(read: [a], write: [a], dms: []), ownRelay: "wss://vault.example.com"),
                       .ask("You'll stop reading from and posting to a.example.com."))
        XCTAssertEqual(removal(a, state(read: [b], write: [b], dms: [b])), .refused(W.notListed("a.example.com")))
    }

    func testRemovingLeavesLookUpsAndTheOtherRelaysAlone() {
        var s = state(read: [a, b], write: [a, b], dms: [a, b])
        s.start.search = [a]
        s.draft.search = [a]
        let next = RiverEdits.removing(a, from: s)
        XCTAssertEqual(next.draft.read, [b])
        XCTAssertEqual(next.draft.write, [b])
        XCTAssertEqual(next.draft.dms, [b])
        XCTAssertEqual(next.draft.search, [a])
    }

    // MARK: Add

    func testWhatCannotBeAddedSaysWhy() {
        let s = state(read: [a], write: [a], dms: [])
        func typed(_ text: String) -> RiverEdits.Typed {
            RiverEdits.typed(text, in: s, pinned: ["", "wss://vault.example.com"], blocked: ["wss://bad.example.com"])
        }
        for bad in ["", "hello", "two words.com", "https://a.example.com"] { XCTAssertEqual(typed(bad), .refused(W.notAnAddress), bad) }
        for mine in ["ws://192.168.1.5:4848", "wss://box.local", "localhost"] { XCTAssertEqual(typed(mine), .refused(W.privateAddress), mine) }
        XCTAssertEqual(typed("A.example.com/"), .refused(W.already("a.example.com")))
        XCTAssertEqual(typed("bad.example.com"), .refused(W.blocked("bad.example.com")))
        XCTAssertEqual(typed("vault.example.com"), .refused(W.ownVault))
        XCTAssertEqual(typed(" relay.example.com "), .relay("wss://relay.example.com"))
    }

    /// The one switch My Web's rows are: on, and off again.
    func testMyWebTurnsAFilterOffAndTheBarHasNoMenu() throws {
        XCTAssertFalse(try AppSource.read("Views/TrustWeb/TrustWebView+MyWeb.swift").contains("if !filters.contains(filter) { toggle(filter) }"))
        XCTAssertFalse(try AppSource.read("Views/TrustWeb/TrustWebView+WOTTabBar.swift").contains("ellipsis"))
    }
}
