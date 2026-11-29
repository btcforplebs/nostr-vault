import XCTest
@testable import MediaLogic

final class ThreadReadRelaysTests: XCTestCase {
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)

    func testRootAuthorIsTheNoteWhenItIsTheRoot() {
        XCTAssertEqual(ThreadReadRelays.rootAuthor(noteId: "r", notePubkey: alice, kind: 1, tags: [], rootId: "r"), alice)
    }

    func testRootAuthorFromNIP10RootTag() {
        let tags = [["e", "r", "", "root", bob], ["e", "p1", "", "reply", alice], ["p", alice]]
        XCTAssertEqual(ThreadReadRelays.rootAuthor(noteId: "n", notePubkey: alice, kind: 1, tags: tags, rootId: "r"), bob)
        // No pubkey slot: the first p, as on Android (the thread starter).
        XCTAssertEqual(ThreadReadRelays.rootAuthor(noteId: "n", notePubkey: alice, kind: 1, tags: [["e", "r", "", "root"], ["p", bob], ["p", alice]], rootId: "r"), bob)
        XCTAssertNil(ThreadReadRelays.rootAuthor(noteId: "n", notePubkey: alice, kind: 1, tags: [["e", "r", "", "root"]], rootId: "r"))
    }

    func testRootAuthorFromNIP22UppercaseP() {
        let tags = [["E", "r"], ["P", bob], ["e", "r"], ["p", bob]]
        XCTAssertEqual(ThreadReadRelays.rootAuthor(noteId: "n", notePubkey: alice, kind: 1111, tags: tags, rootId: "r"), bob)
    }

    func testURLsLocalReadThenThreeInboxDeduped() {
        let urls = ThreadReadRelays.urls(local: "ws://127.0.0.1:7777",
                                         read: ["wss://relay.primal.net", "wss://relay.btcforplebs.com/"],
                                         authorInbox: ["wss://Relay.Primal.net/", "https://x", "wss://in1.example", "wss://in2.example", "wss://in3.example"])
        XCTAssertEqual(urls, ["ws://127.0.0.1:7777", "wss://relay.primal.net", "wss://relay.btcforplebs.com",
                              "wss://in1.example", "wss://in2.example"])
    }
}
