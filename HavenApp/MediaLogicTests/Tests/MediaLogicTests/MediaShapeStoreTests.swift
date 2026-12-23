import XCTest
@testable import MediaLogic

/// Shapes seen before are known on the first draw after a relaunch.
@MainActor
final class MediaShapeStoreTests: XCTestCase {
    private let url = URL(string: "https://example.com/a.jpg")!
    private let other = URL(string: "https://example.com/b.jpg")!
    private var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("media_shapes.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func launch() -> MediaShapes {
        MediaShapes(store: MediaShapeStore(file: file), saveDelay: .milliseconds(20))
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func testShapeIsKnownAfterARelaunch() async {
        let first = launch()
        first[url] = 0.75
        await first.saving?.value
        let second = launch()
        XCTAssertNil(second[url], "read off the main thread, so not there at once")
        await second.loading?.value
        XCTAssertEqual(second[url], 0.75)
        XCTAssertNil(second[other])
    }

    /// A shape seen before the file was read must not replace the file.
    func testEarlySaveKeepsWhatWasSaved() async {
        let first = launch()
        first[url] = 0.75
        await first.saving?.value
        let second = launch()
        second[other] = 2
        await second.saving?.value
        let third = launch()
        await third.loading?.value
        XCTAssertEqual(third[url], 0.75)
        XCTAssertEqual(third[other], 2)
    }

    func testShapesAfterASaveAreSavedToo() async {
        let first = launch()
        first[url] = 0.75
        await first.saving?.value
        first[other] = 2
        await first.saving?.value
        let second = launch()
        await second.loading?.value
        XCTAssertEqual(second[other], 2)
    }

    func testDamagedFileIsUnknownAndIsReplaced() async throws {
        for text in ["", "not json", "[1,2]", #"{"entries":{"a":{"ratio":"x"}}}"#] {
            try write(text)
            let shapes = launch()
            await shapes.loading?.value
            XCTAssertNil(shapes[url])
            shapes[url] = 1.5
            await shapes.saving?.value
            let next = launch()
            await next.loading?.value
            XCTAssertEqual(next[url], 1.5)
        }
    }

    func testNonsenseShapesInTheFileAreUnknown() async throws {
        let key = SavedMediaShapes.key(for: url), good = SavedMediaShapes.key(for: other)
        try write(#"{"entries":{"\#(key)":{"ratio":-1,"at":1},"\#(good)":{"ratio":2,"at":1}}}"#)
        let saved = await MediaShapeStore(file: file).load()
        XCTAssertNil(saved.ratio(for: url))
        XCTAssertEqual(saved.ratio(for: other), 2)
    }

    func testOversizedFileIsNotRead() async throws {
        let key = SavedMediaShapes.key(for: url)
        try write(#"{"entries":{"\#(key)":{"ratio":2,"at":1}}}"# + String(repeating: " ", count: MediaShapeStore.maxFileBytes))
        let saved = await MediaShapeStore(file: file).load()
        XCTAssertNil(saved.ratio(for: url))
    }

    func testTheOldestAreDropped() {
        var shapes = SavedMediaShapes()
        for i in 0..<30 {
            shapes.store(1, for: URL(string: "https://example.com/\(i)")!, now: Date(timeIntervalSince1970: Double(i)))
        }
        let kept = shapes.pruned(to: 10)
        XCTAssertEqual(kept.entries.count, 10)
        XCTAssertNil(kept.ratio(for: URL(string: "https://example.com/19")!))
        XCTAssertEqual(kept.ratio(for: URL(string: "https://example.com/20")!), 1)
    }

    /// A full list still fits under the size at which a file is ignored.
    func testAFullListIsReadBack() async {
        var shapes = SavedMediaShapes()
        for i in 0..<(SavedMediaShapes.maxEntries + 5) {
            shapes.store(1.0 / 3, for: URL(string: "https://example.com/\(i)")!)
        }
        let store = MediaShapeStore(file: file)
        await store.save(shapes)
        let read = await store.load()
        XCTAssertEqual(read.entries.count, SavedMediaShapes.maxEntries)
    }

    func testTheNewerAnswerWins() {
        var old = SavedMediaShapes(), new = SavedMediaShapes()
        old.store(1, for: url, now: Date(timeIntervalSince1970: 1))
        new.store(2, for: url, now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(old.merging(new).ratio(for: url), 2)
        XCTAssertEqual(new.merging(old).ratio(for: url), 2)
    }

    func testTheFileDoesNotNameTheLink() async throws {
        let shapes = launch()
        shapes[url] = 1.5
        await shapes.saving?.value
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("example"))
    }
}
