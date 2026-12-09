import XCTest
@testable import MediaLogic

/// Profile load fix 1: a profile seen before opens with its last posts.
final class ProfileNotesSnapshotTests: XCTestCase {
    private let owner = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)

    private func note(_ id: String, at seconds: TimeInterval, by pubkey: String? = nil, repostedBy: String? = nil) -> FeedNote {
        FeedNote(id: id, pubkey: pubkey ?? owner, content: "post \(id)", createdAt: Date(timeIntervalSince1970: seconds),
                 tags: [], kind: 1, repostedBy: repostedBy, verify: { _ in true })
    }

    func testKeepsTheNewestOwnPostsOnly() {
        let notes = (0..<40).map { note("n\($0)", at: TimeInterval($0)) }
            + [note("x", at: 100, by: other), note("r", at: 99, by: other, repostedBy: owner)]
        let kept = ProfileNotesSnapshot.trimmed(notes, owner: owner, keep: 5)
        XCTAssertEqual(kept.map(\.id), ["r", "n39", "n38", "n37", "n36"])
    }

    /// A relay stopped at its limit: a kept post older than everything it
    /// sent would make paging skip the posts in between.
    func testDropsKeptPostsBelowAFullPage() {
        let snapshot = [note("old1", at: 10), note("old2", at: 20), note("seen", at: 30), note("new", at: 60)]
        let drop = ProfileNotesSnapshot.idsToDrop(
            snapshot: snapshot, oldestFetched: Date(timeIntervalSince1970: 50),
            fetchedIds: ["seen"], relayHitLimit: true)
        XCTAssertEqual(drop, ["old1", "old2"])
    }

    /// Every relay sent all it has: nothing is missing in between.
    func testKeepsEverythingWhenNoRelayHitItsLimit() {
        let snapshot = [note("old1", at: 10)]
        XCTAssertEqual(ProfileNotesSnapshot.idsToDrop(
            snapshot: snapshot, oldestFetched: Date(timeIntervalSince1970: 50), fetchedIds: [], relayHitLimit: false), [])
    }

    /// Offline: the kept posts are all there is to show.
    func testKeepsEverythingWithNoAnswer() {
        XCTAssertEqual(ProfileNotesSnapshot.idsToDrop(
            snapshot: [note("a", at: 1)], oldestFetched: nil, fetchedIds: [], relayHitLimit: true), [])
    }

    private let me = String(repeating: "c", count: 64)
    private let them = String(repeating: "d", count: 64)

    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pns-\(UUID().uuidString)")
    }

    private func pubkey(_ n: Int) -> String { String(format: "%064x", n) }

    func testStoreReadsBackFromDiskAfterARelaunch() throws {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(root: dir, account: { self.me })
        store.save([note("a", at: 2), note("b", at: 1), note("x", at: 3, by: other)], for: owner)
        store.flushWrites()
        store.dropMemory()
        let back = store.notes(for: owner)
        XCTAssertEqual(back.map(\.id), ["a", "b"])
        XCTAssertEqual(back.first?.content, "post a")
        XCTAssertEqual(back.first?.createdAt, Date(timeIntervalSince1970: 2))
    }

    func testStoreIgnoresNamesThatAreNotPubkeys() {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(root: dir, account: { self.me })
        store.save([note("a", at: 2, by: "../x")], for: "../x")
        store.flushWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    /// Each account has its own folder, and a switch forgets the memory
    /// of the account before.
    func testStoreKeepsAccountsApart() {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        var account = me
        let store = ProfileNotesSnapshot.Store(root: dir, account: { account })
        store.save([note("a", at: 1)], for: owner)
        store.flushWrites()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(me)/\(owner).json").path))

        account = them
        XCTAssertEqual(store.notes(for: owner).map(\.id), [])
        store.save([note("b", at: 2)], for: owner)
        store.flushWrites()
        XCTAssertEqual(store.notes(for: owner).map(\.id), ["b"])

        account = me
        XCTAssertEqual(store.notes(for: owner).map(\.id), ["a"])
    }

    /// Signed out (or a name that is no pubkey): nothing read or written.
    func testStoreDoesNothingWithoutAnAccount() {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(root: dir, account: { "" })
        store.save([note("a", at: 1)], for: owner)
        store.flushWrites()
        XCTAssertTrue(store.notes(for: owner).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    /// Past the limit the least recently used files go; a file just read
    /// counts as used.
    func testStoreTrimsTheOldestFilesPastTheLimit() throws {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(root: dir, account: { self.me }, diskLimit: 3)
        let folder = dir.appendingPathComponent(me)
        let fm = FileManager.default
        for n in 1...3 {
            store.save([note("p\(n)", at: 1, by: pubkey(n))], for: pubkey(n))
            store.flushWrites()
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(n * 1000))],
                                 ofItemAtPath: folder.appendingPathComponent("\(pubkey(n)).json").path)
        }
        store.dropMemory()
        _ = store.notes(for: pubkey(1)) // opening 1 makes 2 the oldest
        store.flushWrites()
        store.save([note("p4", at: 1, by: pubkey(4))], for: pubkey(4))
        store.flushWrites()
        let names = Set(try fm.contentsOfDirectory(atPath: folder.path))
        XCTAssertEqual(names, Set([1, 3, 4].map { "\(pubkey($0)).json" }))
    }

    /// Files from before the per-account folders are removed on the first
    /// save; other accounts' folders stay.
    func testStoreRemovesTheOldSharedFilesOnce() throws {
        let dir = tempRoot()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent(them), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(owner).json"))
        try Data("[]".utf8).write(to: dir.appendingPathComponent("\(them)/\(owner).json"))
        let store = ProfileNotesSnapshot.Store(root: dir, account: { self.me })
        store.save([note("a", at: 1)], for: owner)
        store.flushWrites()
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("\(owner).json").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("\(them)/\(owner).json").path))
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("\(me)/\(owner).json").path))
    }

    /// The loader draws the snapshot when it opens and saves on leaving.
    func testLoaderUsesTheSnapshot() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp/Views/Profile").standardized
        let loading = try String(contentsOf: app.appendingPathComponent("ProfileFeedLoader+Loading.swift"), encoding: .utf8)
        XCTAssertTrue(loading.contains("ProfileNotesSnapshot.Store.shared.notes(for: pubkey)"))
        XCTAssertTrue(loading.contains("ProfileNotesSnapshot.Store.shared.save(profileNotes, for: pubkey)"))
    }
}
