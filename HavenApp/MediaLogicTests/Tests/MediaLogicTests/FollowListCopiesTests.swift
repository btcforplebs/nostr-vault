import XCTest
@testable import MediaLogic

/// Following Backup became part of List backups (Logen 2026-12-22). What must
/// not be lost: every copy already on a device, the automatic saving, and a
/// restore that uses the right account, keeps the list it replaces and says so.
@MainActor
final class FollowListCopiesTests: XCTestCase {
    private let me = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("follow-copies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ json: String, for npub: String) throws {
        try Data(json.utf8).write(to: folder.appendingPathComponent("following_snapshots_\(npub).json"))
    }

    private func save(_ service: FollowingBackupService, _ people: [String], at: Int64?, for npub: String) {
        service.maybeCreateSnapshot(pubkeys: people, pTags: people.map { ["p", $0] }, contactListContent: "",
                                    contactListCreatedAt: at, forAccountKey: npub)
    }

    // MARK: 1. Copies already on the device

    /// The file as the builds before this one wrote it, with a first copy
    /// from before `contactListCreatedAt` existed.
    func testCopiesFromAnOlderBuildAllShowAndCanBeRestored() throws {
        try write("""
        {"snapshots":[
         {"id":"11111111-1111-1111-1111-111111111111","capturedAt":700000000,"pubkeys":["p1","p2"],
          "pTags":[["p","p1","wss://r","Ann"],["p","p2"]],"contactListContent":"old"},
         {"id":"22222222-2222-2222-2222-222222222222","capturedAt":800000000,"pubkeys":["p3"],
          "pTags":[["p","p3"]],"contactListContent":"","contactListCreatedAt":1750000000}]}
        """, for: "npub1me")
        let service = FollowingBackupService(directory: folder)
        service.loadIfNeeded(forAccountKey: "npub1me")
        let versions = service.copies(forAccountKey: "npub1me").map { FollowListCopies.version($0, pubkey: me) }

        XCTAssertEqual(versions.count, 2)
        XCTAssertEqual(versions.map(\.createdAt), [1_678_307_200, 1_750_000_000], "saved date, then the list's own")
        XCTAssertEqual(ListHistory.restored(versions[0], current: nil).tags, [["p", "p1", "wss://r", "Ann"], ["p", "p2"]],
                       "relay hints and names come back too")
        XCTAssertEqual(Set(versions.map(\.id)).count, 2)
        XCTAssertTrue(versions.allSatisfy { $0.pubkey == me && $0.kind == 3 })
    }

    func testTheFollowsRowIsThereWhenTheVaultHasNoVersions() {
        XCTAssertEqual(FollowListCopies.keys([]), [FollowListCopies.key])
        let mutes = ListHistory.Key(kind: 10000, d: ""), profile = ListHistory.Key(kind: 0, d: "")
        XCTAssertEqual(FollowListCopies.keys([profile, mutes]), [profile, FollowListCopies.key, mutes])
        XCTAssertEqual(FollowListCopies.keys([FollowListCopies.key]), [FollowListCopies.key])
    }

    /// The app itself still reads the folder and name older builds used.
    func testTheFileNameHasNotMoved() throws {
        let text = try source("Services/FollowingBackupService.swift")
        XCTAssertTrue(text.contains(#""following_snapshots_\(key.replacingOccurrences(of: "/", with: "_")).json""#))
        XCTAssertTrue(text.contains(#"appSupport.appendingPathComponent("Haven", isDirectory: true)"#))
        XCTAssertTrue(text.contains("static let shared = FollowingBackupService()"), "the app's own folder")
    }

    // MARK: 2. Automatic saving

    func testAChangedListIsSavedAndReadBack() {
        let service = FollowingBackupService(directory: folder)
        save(service, ["p1"], at: 10, for: "npub1me")
        save(service, ["p1", "p2"], at: 20, for: "npub1me")
        save(service, ["p2", "p1"], at: 30, for: "npub1me")
        save(service, [], at: 40, for: "npub1me")
        service.loadSnapshots(forAccountKey: "npub1me")
        XCTAssertEqual(service.snapshots.map(\.pubkeys), [["p1"], ["p1", "p2"]], "no copy for the same people, or for nobody")
        XCTAssertEqual(service.latestContactListCreatedAt(forAccountKey: "npub1me"), 30)

        let nextLaunch = FollowingBackupService(directory: folder)
        nextLaunch.loadIfNeeded(forAccountKey: "npub1me")
        XCTAssertEqual(nextLaunch.snapshots.count, 2)
    }

    func testTheNewest50AreKept() {
        let service = FollowingBackupService(directory: folder)
        for n in 1...53 { save(service, ["p\(n)"], at: Int64(n), for: "npub1me") }
        service.loadSnapshots(forAccountKey: "npub1me")
        XCTAssertEqual(service.snapshots.count, 50)
        XCTAssertEqual(service.snapshots.first?.pubkeys, ["p4"])
    }

    func testTheFeedStillSavesEveryListItLoadsOrSigns() throws {
        for file in ["Services/Feed/FeedService+ContactList.swift", "Services/Feed/FeedService+Follow.swift"] {
            XCTAssertTrue(try source(file).contains("FollowingBackupService.shared.maybeCreateSnapshot("), file)
        }
        XCTAssertTrue(try source("Services/FeedService.swift").contains("FollowingBackupService.shared.loadSnapshots("))
    }

    /// Deleting on one account's page after another account was loaded used
    /// to save the other's copies into its file.
    func testDeletingNeverMixesTwoAccounts() {
        let service = FollowingBackupService(directory: folder)
        save(service, ["p1"], at: 1, for: "npub1me")
        save(service, ["p2"], at: 2, for: "npub1me")
        let first = service.snapshots[0].id
        save(service, ["x"], at: 3, for: "npub1other")
        XCTAssertEqual(service.copies(forAccountKey: "npub1me").count, 0, "another account's are loaded")
        service.deleteSnapshot(id: first, forAccountKey: "npub1me")
        service.loadSnapshots(forAccountKey: "npub1me")
        XCTAssertEqual(service.snapshots.map(\.pubkeys), [["p2"]])
        service.loadSnapshots(forAccountKey: "npub1other")
        XCTAssertEqual(service.snapshots.map(\.pubkeys), [["x"]])
    }

    // MARK: 3. Restoring

    func testARestoreSaysWhatItReplaces() {
        let old = ListVersion(id: "o", pubkey: me, kind: 3, createdAt: 100, tags: [["p", "p1"]], content: "")
        func now(_ at: Int64) -> ListVersion {
            ListVersion(id: "n", pubkey: me, kind: 3, createdAt: at, tags: [["p", "p2"], ["p", "p3"]], content: "")
        }
        let day: (Int64) -> String = { "day \($0)" }
        XCTAssertEqual(ListVersionWording.replaces(now(200), restoring: old, date: day),
                       "This replaces your newer follows, from day 200: 2 follows.")
        XCTAssertEqual(ListVersionWording.replaces(now(50), restoring: old, date: day),
                       "This replaces your follows, from day 50: 2 follows.")
        XCTAssertNil(ListVersionWording.replaces(nil, restoring: old, date: day))
    }

    /// The feed reads more relays than a restore asks, so the newest list can
    /// be only on this device (Tron, #4121).
    func testARestoreSaysWhenOnlyThisDeviceHasANewerList() throws {
        func list(_ at: Int64, _ people: String...) -> ListVersion {
            ListVersion(id: "\(at)", pubkey: me, kind: 3, createdAt: at, tags: people.map { ["p", $0] }, content: "")
        }
        let old = list(1000, "p1"), here = list(2000, "p1", "p2", "p3")
        func newer(_ current: ListVersion?, copies: [ListVersion]? = nil) -> ListVersion? {
            FollowListCopies.newerOnDevice(copies ?? [old, here], restoring: old, current: current)
        }
        XCTAssertEqual(newer(nil), here, "nothing in the vault or on relays")
        XCTAssertEqual(newer(list(500, "p9")), here, "they only have an older one")
        XCTAssertEqual(newer(nil, copies: [here, old]), here, "newest by date, not by place")
        XCTAssertNil(newer(list(3000, "p9")), "the newest list was found: the usual line says so")
        XCTAssertNil(newer(list(500, "p3", "p2", "p1")), "same people as the list found")
        XCTAssertNil(newer(nil, copies: [list(2000, "p1")]), "same people as the one restored")
        XCTAssertNil(newer(nil, copies: [old]))
        XCTAssertNil(newer(nil, copies: []))
        XCTAssertTrue(FollowListCopies.newerLine(here) { "day \($0)" }
            .hasPrefix("This device has a newer copy of your follows, from day 2000: 3 follows. "))
        XCTAssertTrue(FollowListCopies.restoredLine(replacedAList: true).contains("vault still keeps"))
        XCTAssertEqual(FollowListCopies.restoredLine(replacedAList: false), "Restored.")
        let sheet = try source("Views/ListBackup/ListRestoreView.swift")
        for wired in ["newerHere = FollowListCopies.newerOnDevice(", "FollowListCopies.newerLine(newerHere", "restoredLine(replacedAList: preview?.current != nil)"] {
            XCTAssertTrue(sheet.contains(wired), wired)
        }
    }

    /// One way to restore follows: restoreList, which checks the account,
    /// fetches the newest list and keeps it in the vault first.
    func testEveryFollowRestoreGoesThroughTheListRestore() throws {
        XCTAssertFalse(try source("Services/Feed/FeedService+Follow.swift").contains("restoreContactList"))
        XCTAssertTrue(try source("Views/ListBackup/ListVersionsView.swift").contains("ListRestoreView(old: $0.old, from: $0.from)"))

        let sheet = try source("Views/ListBackup/ListRestoreView.swift")
        let vault = try XCTUnwrap(sheet.range(of: "guard await service.load(), service.author == old.pubkey else"))
        let preview = try XCTUnwrap(sheet.range(of: "service.preview(old)"))
        XCTAssertLessThan(vault.lowerBound, preview.lowerBound, "no answer from the vault, no restore")

        let restore = try source("Services/Nostr/NostrService+ListRestore.swift")
        var from = restore.startIndex
        for step in ["hexString == old.pubkey else", "current?.id == preview.current?.id else", "VaultSocket.publish(current)",
                     "signAsNpub: npub", "VaultSocket.publish(signed)", "return await sendNewVersion(signed, on: current)"] {
            let found = try XCTUnwrap(restore.range(of: step, range: from..<restore.endIndex), step)
            from = found.upperBound
        }
    }

    // MARK: Scan Relays

    func testAScanTakesOnlyTheAccountsOwnFollowLists() {
        func event(_ change: [String: Any] = [:]) -> [String: Any] {
            ["id": "e", "pubkey": me, "kind": 3, "created_at": 5, "content": "c",
             "tags": [["p", "p1"], ["client", "Primal"]]].merging(change) { $1 }
        }
        let version = FollowListCopies.version(event: event(), pubkey: me)
        XCTAssertEqual(version, ListVersion(id: "e", pubkey: me, kind: 3, createdAt: 5, tags: [["p", "p1"], ["client", "Primal"]], content: "c"))
        XCTAssertNil(FollowListCopies.version(event: event(["pubkey": other]), pubkey: me))
        XCTAssertNil(FollowListCopies.version(event: event(["kind": 10000]), pubkey: me))
        XCTAssertNil(FollowListCopies.version(event: event(["tags": [["client", "Primal"]]]), pubkey: me), "nobody on it")
    }

    func testAScanSaysWhatHappened() {
        func say(_ found: Int, _ held: Int, _ answered: Int, _ asked: Int) -> String {
            FollowListCopies.scanSummary(found: found, held: held, answered: answered, asked: asked)
        }
        XCTAssertEqual(say(0, 0, 3, 3), "No follow lists found.")
        XCTAssertEqual(say(0, 0, 1, 3), "No follow lists found. 2 of 3 relays didn't answer.")
        XCTAssertEqual(say(1, 1, 3, 3), "Found 1 follow list, already in your vault.")
        XCTAssertEqual(say(4, 1, 3, 3), "Found 4 follow lists, 1 already in your vault.")
        XCTAssertEqual(say(2, 0, 3, 3), "Found 2 follow lists.")
        XCTAssertEqual(say(0, 0, 0, 0), "There are no relays to ask.")
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
