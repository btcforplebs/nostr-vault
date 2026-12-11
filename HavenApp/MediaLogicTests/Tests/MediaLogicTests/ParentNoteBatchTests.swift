import XCTest
@testable import MediaLogic

/// Fetched parent notes used to go into `FeedService.parentNotesCache` one at
/// a time. The cache is `@Published`, so each write copied the whole
/// dictionary and redrew the feed, and a burst jammed the main thread (the
/// build 107 watchdog kill, RESEARCH/NV_IPHONE_MAIN_THREAD_109_2026_12_11.md).
/// They now wait in a `ParentNoteBatch` and go in with one write.
final class ParentNoteBatchTests: XCTestCase {
    /// Counts writes the way `@Published` sees them: one per set.
    private final class Cache {
        var writes = 0
        var notes: [String: String] = [:] { didSet { writes += 1 } }
    }

    func testABurstIsOneWriteAndLosesNothing() {
        let cache = Cache()
        cache.notes = ["old": "kept"]
        cache.writes = 0
        var batch = ParentNoteBatch<String>()
        for i in 0..<300 { batch.add("note \(i)", id: "id\(i)") }

        XCTAssertEqual(cache.writes, 0, "arrivals must not touch the published cache")
        XCTAssertEqual(batch.count, 300)

        cache.notes = batch.merged(into: cache.notes)

        XCTAssertEqual(cache.writes, 1, "300 parents should be one publish, not 300")
        XCTAssertEqual(cache.notes.count, 301)
        XCTAssertEqual(cache.notes["old"], "kept")
        for i in 0..<300 { XCTAssertEqual(cache.notes["id\(i)"], "note \(i)") }
        XCTAssertTrue(batch.isEmpty, "a merged batch must not go in twice")
    }

    func testAWaitingNoteIsFoundBeforeTheFlush() {
        var batch = ParentNoteBatch<String>()
        batch.add("hello", id: "a")
        XCTAssertEqual(batch["a"], "hello")
        XCTAssertEqual(batch.first { $0 == "hello" }, "hello")
        XCTAssertNil(batch["b"])
    }

    func testANoteDeletedWhileWaitingStaysOut() {
        var batch = ParentNoteBatch<String>()
        batch.add("gone", id: "deleted")
        batch.add("stays", id: "live")
        let out = batch.merged(into: [:]) { $0 == "deleted" }
        XCTAssertEqual(out, ["live": "stays"])
        XCTAssertTrue(batch.isEmpty)
    }

    func testRemoveAndDrop() {
        var batch = ParentNoteBatch<String>()
        batch.add("x", id: "a")
        batch.add("y", id: "b")
        batch.remove("a")
        XCTAssertNil(batch["a"])
        XCTAssertEqual(batch["b"], "y")
        batch.drop()
        XCTAssertEqual(batch.merged(into: ["c": "z"]), ["c": "z"], "a reset must not bring old parents back")
    }

    func testAnEmptyBatchLeavesTheCacheAsItWas() {
        var batch = ParentNoteBatch<String>()
        XCTAssertEqual(batch.merged(into: ["a": "x"]), ["a": "x"])
    }

    // MARK: - Wiring: FeedService is not in this package, so read its source.

    private static let appRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("HavenApp")

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.appRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// The body of `func name(` up to the next `func ` at the same file.
    private func body(of name: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: "func \(name)("), "\(name) not found")
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\n    func ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    func testParentArrivalsDoNotWriteThePublishedCache() throws {
        let fetching = try source("Services/Feed/FeedService+NoteFetching.swift")
        let handler = try body(of: "handleParentNoteFetch", in: fetching)
        XCTAssertFalse(handler.contains("parentNotesCache[id] = note"),
                       "each parent must not be its own write to the @Published cache")
        XCTAssertFalse(handler.contains("parentNotesCache ="),
                       "the handler must not assign the @Published cache per arrival")
        XCTAssertTrue(handler.contains("parentNoteBatch.add(note, id: id)"))

        let apply = try body(of: "applyPendingParentNotes", in: fetching)
        XCTAssertEqual(apply.components(separatedBy: "parentNotesCache = ").count - 1, 1,
                       "the flush must write the cache exactly once")
    }

    func testTheFlushAppliesParentsBeforeRowsRepair() throws {
        let service = try source("Services/FeedService.swift")
        let flush = try body(of: "noteReferencedNoteArrived", in: service)
        let apply = try XCTUnwrap(flush.range(of: "applyPendingParentNotes()"))
        let signal = try XCTUnwrap(flush.range(of: "referencedNoteUpdates = "))
        XCTAssertTrue(apply.lowerBound < signal.lowerBound,
                      "rows repair from the cache, so parents go in first")
    }

    func testLookupsReadWaitingParents() throws {
        let ops = try source("Services/Feed/FeedService+NoteOperations.swift")
        XCTAssertTrue(ops.contains("parentNotesCache[id] ?? parentNoteBatch[id]"),
                      "findNote must see a parent that is waiting, or it is fetched twice")
        XCTAssertTrue(ops.contains("?? parentNoteBatch.first(where: match)"))
        XCTAssertTrue(try source("Services/FeedService.swift")
            .contains("if parentNotesCache.isEmpty { parentNoteBatch.drop() }"),
                      "a reset must drop the parents still waiting")
    }
}
