import XCTest
@testable import MediaLogic

/// Each account's follow list that no relay took yet: built on by the next
/// edit, kept over a relaunch, and only ever its own account's.
@MainActor
final class UnsentFollowListsTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("unsent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    /// A new one reads only the files, as after a relaunch.
    private func launch() -> UnsentFollowLists { UnsentFollowLists(directory: folder, isSigned: { $0.sig == "s" }) }

    private func list(_ id: String, at date: Int64 = 200, by pubkey: String? = nil, kind: Int = 3) -> UnsentList {
        UnsentList(NostrEvent(id: id, pubkey: pubkey ?? me, created_at: date, kind: kind, tags: [["p", "ann"]], content: "", sig: "s"), on: nil)
    }

    func testItSurvivesARelaunchUntilARelayTakesIt() {
        launch().save(list("one"), for: me)
        XCTAssertEqual(launch().list(for: me)?.event.id, "one")
        XCTAssertEqual(launch().list(for: me)?.event.sig, "s", "sent as it was signed")
        launch().taken(list("one").event, for: me)
        XCTAssertNil(launch().list(for: me))
        XCTAssertNil(launch().last(for: me))
    }

    func testAnOlderOnesLateYesLeavesTheNewerWaiting() {
        let lists = launch()
        lists.save(list("one"), for: me)
        lists.save(list("two", at: 300), for: me)
        lists.taken(list("one").event, for: me)
        XCTAssertEqual(launch().list(for: me)?.event.id, "two")
    }

    func testEachAccountHasItsOwn() throws {
        let lists = launch()
        lists.save(list("mine"), for: me)
        XCTAssertNil(launch().list(for: other))
        XCTAssertFalse(lists.save(list("mine"), for: other), "never kept as another account's")
        XCTAssertFalse(lists.save(list("mutes", kind: 10000), for: me))
        // Even under the other account's file name.
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent.replacingOccurrences(of: me, with: other)))
        XCTAssertNil(launch().list(for: other))
        XCTAssertTrue(AccountDataSweep.belongs(file.lastPathComponent, hex: me, npub: ""), "deleted with the account")
    }

    func testOneAnotherDeviceReplacedIsNeverSentOrBuiltOn() {
        let one = list("one")
        let lists = launch()
        lists.save(one, for: me)
        lists.setAside(one, for: me)
        XCTAssertNil(launch().list(for: me))
        XCTAssertTrue(launch().isReplaced(one.event, by: nil, for: me), "the vault may still call it the newest")
        XCTAssertFalse(launch().isReplaced(list("two").event, by: nil, for: me))
        launch().save(list("two", at: 300), for: me)
        XCTAssertEqual(launch().list(for: me)?.event.id, "two")
    }

    // MARK: - What became of a list (Tron's review 2026-12-23)

    private func state(_ lists: UnsentFollowLists, _ id: String) -> String {
        switch lists.state(of: list(id).event, for: me) {
        case .sent: return "sent"
        case .notSent(let now): return "in \(now.event.id)"
        case .replaced: return "replaced"
        }
    }

    /// A missing list was read as sent: a restore given up said it had worked.
    func testAListGivenUpIsNotSent() {
        let lists = launch(), restore = list("one")
        lists.save(restore, for: me)
        XCTAssertEqual(state(lists, "one"), "in one")
        lists.setAside(restore, for: me)
        XCTAssertEqual(state(lists, "one"), "replaced")
        // The next follow is on the other device's list, and goes out.
        let follow = UnsentList(list("two", at: 300).event, on: list("theirs").event, was: restore, tap: true)
        lists.save(follow, for: me)
        XCTAssertEqual(state(lists, "one"), "replaced")
        lists.taken(follow.event, for: me)
        XCTAssertEqual(state(lists, "one"), "replaced")
        XCTAssertEqual(state(lists, "two"), "sent")
    }

    /// Send again on a restore a later follow carried out.
    func testALaterListCarriesItOut() {
        let lists = launch(), restore = list("one")
        var said: [String] = []
        let hears = lists.settled.sink { said.append("\($0.id) \($0.result)") }
        defer { hears.cancel() }
        lists.save(restore, for: me)
        let follow = UnsentList(list("two", at: 300).event, on: restore.event, was: restore, tap: true)
        lists.save(follow, for: me)
        XCTAssertEqual(state(lists, "one"), "in two")
        lists.taken(follow.event, for: me)
        XCTAssertEqual(state(lists, "one"), "sent")
        XCTAssertEqual(said, ["one sent", "two sent"])
    }

    func testClosingTheAppDuringASendIsRemembered() {
        let lists = launch(), tap = UnsentList(list("one").event, on: nil, tap: true)
        lists.save(tap, for: me)
        lists.sending("one", for: me)
        XCTAssertTrue(lists.awaitsAnswer(for: me))
        XCTAssertEqual(launch().list(for: me)?.inDoubt, true)
        XCTAssertFalse(launch().awaitsAnswer(for: me), "no answer comes any more")
        var no = RelayAnswers()
        no.hear(.asked(["a"]))
        no.hear(.answer(relay: "a", success: false, message: "blocked: no"))
        lists.refused("one", no, for: me)
        XCTAssertFalse(lists.awaitsAnswer(for: me))
        XCTAssertEqual(launch().list(for: me)?.inDoubt, false)
    }

    /// A full disk: the file from before the change goes too.
    func testAFailedSaveLeavesNoOlderList() throws {
        let lists = launch()
        lists.save(list("one"), for: me)
        // Files can't grow for a moment: writing fails, removing works.
        signal(SIGXFSZ, SIG_IGN)
        var limit = rlimit()
        getrlimit(RLIMIT_FSIZE, &limit)
        let before = limit
        limit.rlim_cur = 0
        setrlimit(RLIMIT_FSIZE, &limit)
        lists.save(list("two", at: 300), for: me)
        limit = before
        setrlimit(RLIMIT_FSIZE, &limit)
        XCTAssertEqual(lists.list(for: me)?.event.id, "two", "still sent while the app runs")
        XCTAssertNil(launch().last(for: me))
    }

    /// Readable, but not what was signed.
    func testADamagedFileIsNotUsed() throws {
        launch().save(list("one"), for: me)
        let damaged = UnsentFollowLists(directory: folder, isSigned: { _ in false })
        XCTAssertNil(damaged.last(for: me))
        XCTAssertNil(launch().last(for: me), "and not read again")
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

    /// Every send but the first asks the relays for a newer list; launch
    /// starts with that check.
    func testLaunchSendsItAgainAfterACheck() throws {
        XCTAssertTrue(try source("Services/NostrService.swift").contains("FeedService.resumeUnsentContactLists()"))
        let send = try source("Services/Feed/FeedService+UnsentFollowList.swift")
        XCTAssertTrue(send.contains("sendContactList(list.event, owner: owner, attempt: 1)"))
        XCTAssertTrue(send.contains("guard attempt > 0 else { send(); return }"))
        XCTAssertTrue(send.contains("let check = await NostrService.shared.checkUnsent(list)\n            guard let list = waiting() else { return }"))
    }

    func testARemovedAccountsListIsForgotten() throws {
        XCTAssertTrue(try source("Services/ConfigService+RemoveAccount.swift").contains("FeedService.forgetUnsentContactList(hex)"))
        XCTAssertTrue(try source("Services/Feed/FeedService+UnsentFollowList.swift")
            .contains("UnsentFollowLists.shared.forget(owner)\n        lastSignedContactList[owner] = nil"))
    }
}
