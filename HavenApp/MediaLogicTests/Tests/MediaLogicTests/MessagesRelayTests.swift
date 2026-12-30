import XCTest
@testable import MediaLogic

/// The relay row on top of Messages: what is in it, in which order, and what
/// a launch shows before any relay has answered.
final class MessagesRelayTests: XCTestCase {
    private let me = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
    private func ref(_ host: String, _ id: String) -> GroupRef { GroupRef(relayURL: "wss://\(host)", groupId: id) }

    private func chat(_ ref: GroupRef, at: Int = 0, unread: Int = 0, quiet: Bool = false, voice: Int = 0) -> MessagesChat {
        var c = MessagesChat(ref: ref, name: ref.groupId)
        c.lastAt = at; c.unread = unread; c.quiet = quiet; c.voice = voice
        return c
    }

    private func message(_ ref: GroupRef, _ n: Int, at: Int, mine: Bool = false) throws -> GroupMessage {
        try XCTUnwrap(GroupMessage(event: GroupWireEvent(id: String(format: "%064x", n), pubkey: mine ? me : other, createdAt: at,
                                                         kind: 9, tags: [["h", ref.groupId]], content: "hi"), ref: ref, me: me))
    }

    private func list(_ chats: [MessagesChat], requested: [GroupRef] = []) -> [MessagesRelay] {
        MessagesRelay.list(chats, requested: requested, name: { $0.replacingOccurrences(of: "wss://", with: "") }, icon: { _ in nil })
    }

    func testNewestActivityFirstForRelaysAndTheirChats() {
        let rows = list([chat(ref("a", "old"), at: 10), chat(ref("b", "x"), at: 20), chat(ref("a", "new"), at: 30)])
        XCTAssertEqual(rows.map(\.url), ["wss://a", "wss://b"])
        XCTAssertEqual(rows[0].chats.map(\.name), ["new", "old"])
        XCTAssertEqual(rows[0].lastAt, 30)
    }

    func testATieIsSettledByNameSoTheOrderNeverJumps() {
        let chats = [chat(ref("c", "1")), chat(ref("a", "1")), chat(ref("b", "1"))]
        XCTAssertEqual(list(chats).map(\.name), ["a", "b", "c"])
        XCTAssertEqual(list(chats.reversed()), list(chats))
    }

    func testAQuietChatIsLeftOutOfItsRelaysCount() {
        let row = list([chat(ref("a", "1"), unread: 3), chat(ref("a", "2"), unread: 9, quiet: true), chat(ref("a", "3"), voice: 2)])[0]
        XCTAssertEqual(row.unread, 3)
        XCTAssertEqual(row.inVoice, 2)
        XCTAssertEqual(row.spoken, "3 chats, 3 new, 2 in voice")
    }

    func testARelayWithOnlyARequestWaitingIsStillReachable() {
        let rows = list([chat(ref("a", "1"), at: 5)], requested: [ref("b", "9"), ref("a", "2")])
        XCTAssertEqual(rows.map(\.url), ["wss://a", "wss://b"])
        XCTAssertEqual(rows.map { $0.requested.map(\.groupId) }, [["2"], ["9"]])
        XCTAssertTrue(rows[1].chats.isEmpty)
    }

    /// Before the history is in, the last launch's order and count stand.
    func testSavedValuesStandInUntilTheHistoryIsIn() throws {
        let r = ref("a", "1"), old = chat(r, at: 100, unread: 4)
        var c = chat(r)
        c.fill(messages: [], loaded: false, seen: 50, old: old)
        XCTAssertEqual([c.lastAt, c.unread], [100, 4])
        // Half in: never less than what was shown.
        c.fill(messages: [try message(r, 1, at: 60)], loaded: false, seen: 50, old: old)
        XCTAssertEqual([c.lastAt, c.unread], [100, 4])
        c.fill(messages: [try message(r, 1, at: 60), try message(r, 2, at: 70, mine: true)], loaded: true, seen: 50, old: old)
        XCTAssertEqual([c.lastAt, c.unread], [70, 1])
    }

    func testAChatOpenedSinceTheSaveIsReadEvenBeforeItsHistory() {
        let r = ref("a", "1")
        var c = chat(r)
        c.fill(messages: [], loaded: false, seen: 100, old: chat(r, at: 100, unread: 4))
        XCTAssertEqual(c.unread, 0)
    }

    func testWhatIsSavedComesBackWithoutWhatOnlyThisLaunchKnows() throws {
        var c = chat(ref("a", "1"), at: 7, unread: 2, voice: 3)
        c.picture = "https://a/p.jpg"; c.problem = "Can't reach a"; c.loaded = true; c.lastID = "x"
        let back = try JSONDecoder().decode([MessagesRelay].self, from: JSONEncoder().encode(list([c], requested: [ref("a", "2")])))
        let saved = back[0].chats[0]
        XCTAssertEqual([saved.lastAt, saved.unread, saved.voice], [7, 2, 0])
        XCTAssertEqual(saved.picture, "https://a/p.jpg")
        XCTAssertNil(saved.problem)
        XCTAssertFalse(saved.loaded)
        XCTAssertEqual(back[0].requested, [ref("a", "2")])
    }

    func testOnlyAnHttpsPictureIsLoaded() {
        XCTAssertNil(MessagesRelay.https("http://a/p.jpg"))
        XCTAssertNil(MessagesRelay.https(nil))
        XCTAssertNotNil(MessagesRelay.https("https://a/p.jpg"))
    }

    func testTheCountStopsAt99() {
        XCTAssertEqual(MessagesRelay.badge(99), "99")
        XCTAssertEqual(MessagesRelay.badge(100), "99+")
    }

    // MARK: The join sheet's relay on its own

    func testARelayAloneIsRead() {
        XCTAssertEqual(GroupRef.relayAlone("Groups.Example"), "wss://groups.example")
        XCTAssertEqual(GroupRef.relayAlone(" wss://groups.example/ "), "wss://groups.example")
        for text in ["groups.example'abc", "naddr1abc", "hello", "look at groups.example", "ws://groups.example",
                     "wss://127.0.0.1", "wss://192.168.1.4", "npub1x.fips", "https://groups.example", ""] {
            XCTAssertNil(GroupRef.relayAlone(text), text)
        }
    }

    // MARK: Wiring

    /// Nothing is sorted or asked for while the row draws.
    func testTheRowDrawsOnlyWhatIsReady() throws {
        let row = try AppSource.read("Views/Groups/MessagesRelaysSection.swift")
        for word in ["GroupService", "sorted", "RelayPageReader", "fetch"] { XCTAssertFalse(row.contains(word), word) }
        XCTAssertFalse(try AppSource.read("Views/DMInboxView.swift").contains("@ObservedObject private var groups"))
    }
}
