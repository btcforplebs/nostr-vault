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

    func testStoreReadsBackFromDiskAfterARelaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(directory: dir)
        store.save([note("a", at: 2), note("b", at: 1), note("x", at: 3, by: other)], for: owner)
        store.flushWrites()
        store.dropMemory()
        let back = store.notes(for: owner)
        XCTAssertEqual(back.map(\.id), ["a", "b"])
        XCTAssertEqual(back.first?.content, "post a")
        XCTAssertEqual(back.first?.createdAt, Date(timeIntervalSince1970: 2))
    }

    func testStoreIgnoresNamesThatAreNotPubkeys() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProfileNotesSnapshot.Store(directory: dir)
        store.save([note("a", at: 2, by: "../x")], for: "../x")
        store.flushWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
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
