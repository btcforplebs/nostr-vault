import XCTest
@testable import MediaLogic

/// Two switches on a device's page tapped together: both started from the same
/// published list, so only the one signed last was published.
@MainActor
final class VaultListQuickEditsTests: XCTestCase {
    private static let me = String(repeating: "1", count: 64)
    private static func event(_ tags: [[String]], at: Int64, kind: Int = 10063, by author: String = me) -> NostrEvent {
        NostrEvent(id: "\(kind)-\(at)", pubkey: author, created_at: at, kind: kind, tags: tags, content: "", sig: "")
    }

    func testBothChangesStickWhenTheRelayIsSlowToSendTheListBack() async {
        let old = Self.event([["server", "https://mine.example"]], at: 10)
        var sent: [NostrEvent] = []
        var signed = OwnSignedLists()
        let queue = ListEditQueue()
        func tap(_ server: String, fails: Bool = false) async -> Bool {
            await queue.run {
                try? await Task.sleep(nanoseconds: 5_000_000)
                let base = signed.newer(than: old, kind: 10063, author: Self.me)! // the relay still sends the old one
                try? await Task.sleep(nanoseconds: 10_000_000)
                if fails { return false }
                let event = Self.event(base.tags + [["server", server]], at: base.created_at + 1)
                signed.note(event)
                sent.append(event)
                return true
            }
        }
        async let a = tap("https://a.example")
        async let broken = tap("https://broken.example", fails: true)
        async let b = tap("https://b.example")
        let saved = await [a, broken, b]
        XCTAssertEqual(saved, [true, false, true])
        XCTAssertEqual(Set(sent.last?.tags.map { $0[1] } ?? []), ["https://mine.example", "https://a.example", "https://b.example"])
    }

    /// Media Servers: add a server, Save, remove it, Save before the first is signed.
    func testAServerRemovedBeforeItsSaveWasSignedGoes() async {
        let queue = ListEditQueue()
        var published = ["https://mine.example"], managed = ["https://mine.example"]
        var started = false
        func save(_ servers: [String]) async {
            await queue.run {
                started = true
                let before = Set(managed)
                try? await Task.sleep(nanoseconds: 10_000_000)
                published = HomeVaultLogic.mergeServerList(existing: published, current: servers, previouslyManaged: before,
                                                           ownMeshNpub: nil, removed: []) ?? published
                managed = servers
            }
        }
        let add = Task { await save(["https://mine.example", "https://a.example"]) }
        while !started { await Task.yield() }
        await save(["https://mine.example"])
        await add.value
        XCTAssertEqual(published, ["https://mine.example"])
    }

    func testANewerListFromTheRelaysWins() {
        var signed = OwnSignedLists()
        signed.note(Self.event([["server", "https://a.example"]], at: 20))
        signed.note(Self.event([], at: 15))
        XCTAssertEqual(signed.held(kind: 10063, author: Self.me)?.created_at, 20)
        XCTAssertEqual(signed.newer(than: Self.event([], at: 30), kind: 10063, author: Self.me)?.created_at, 30)
        XCTAssertEqual(signed.newer(than: nil, kind: 10063, author: Self.me)?.created_at, 20)
        XCTAssertNil(signed.newer(than: nil, kind: 10002, author: Self.me), "another list")
        XCTAssertNil(signed.newer(than: nil, kind: 10063, author: String(repeating: "2", count: 64)), "another account")
    }

    func testEveryEditOfTheseListsWaitsItsTurn() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/Nostr")
        let edit = try String(contentsOf: app.appendingPathComponent("DesktopVaultListEdit.swift"), encoding: .utf8)
        XCTAssertTrue(edit.contains("await queue.run { await editNow("))
        XCTAssertTrue(edit.contains("let line = await queue.run {"))
        XCTAssertTrue(edit.contains("await queue.run { await removeNow("))
        XCTAssertTrue(edit.contains("signed.newer(than: lookup.event, kind: list.rawValue, author: owner)"))
        XCTAssertTrue(edit.contains("held: signed.held(kind: 10063, author: owner)"))
        XCTAssertTrue(edit.contains("signed.note(event)"))
        let servers = try String(contentsOf: app.appendingPathComponent("NostrService+ListPublishing.swift"), encoding: .utf8)
        let turn = try XCTUnwrap(servers.range(of: "DesktopVaultListEdit.inTurn { [self] in"))
        let managed = try XCTUnwrap(servers.range(of: "let previouslyManaged = "))
        XCTAssertLessThan(turn.lowerBound, managed.lowerBound, "what the Save before it added counts")
        XCTAssertTrue(servers.contains("DesktopVaultListEdit.noteSigned(event)"))
    }

    /// Save in Relays, and a Vault switch tapped around it.
    func testSaveInRelaysWaitsItsTurnToo() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        let view = try String(contentsOf: app.appendingPathComponent("Views/RelayMatrixView.swift"), encoding: .utf8)
        let save = try XCTUnwrap(view.components(separatedBy: "private func save(").last?.components(separatedBy: "private func commit(").first)
        let turn = try XCTUnwrap(save.range(of: "DesktopVaultListEdit.inTurn {"))
        let look = try XCTUnwrap(save.range(of: "lookupRelayLists(for: account)"))
        XCTAssertLessThan(turn.lowerBound, look.lowerBound, "read in turn")
        XCTAssertTrue(save.contains("await publish(plan, over: fresh"), "and signed before the turn ends")
        let lists = try String(contentsOf: app.appendingPathComponent("Services/Nostr/NostrService+RelayListSave.swift"), encoding: .utf8)
        XCTAssertEqual(lists.components(separatedBy: "DesktopVaultListEdit.noteSigned(event)").count, 3, "10002 and 10050")
        XCTAssertEqual(lists.components(separatedBy: "DesktopVaultListEdit.newest(").count, 3)
        XCTAssertFalse(lists.contains("        Task {"), "nothing signs outside the turn")
    }
}
