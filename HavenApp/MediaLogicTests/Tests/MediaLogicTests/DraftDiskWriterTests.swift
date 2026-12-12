import XCTest
@testable import MediaLogic

final class DraftDiskWriterTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("draft-writer-\(UUID().uuidString).json")
    }

    func testDurableWriteIsOnDiskWhenItReturns() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        DraftDiskWriter().write(to: url, durable: true) { Data("posted".utf8) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "posted")
    }

    func testBackgroundWritesLandInOrder() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = DraftDiskWriter()
        for i in 0..<50 {
            writer.write(to: url, durable: false) {
                // The first writes are the slowest: an unordered queue would
                // let one of them land last.
                if i < 5 { Thread.sleep(forTimeInterval: 0.01) }
                return Data("v\(i)".utf8)
            }
        }
        writer.drain()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "v49")
    }

    func testDurableWriteWaitsForEarlierBackgroundWrites() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = DraftDiskWriter()
        writer.write(to: url, durable: false) {
            Thread.sleep(forTimeInterval: 0.05)
            return Data("autosave".utf8)
        }
        writer.write(to: url, durable: true) { Data("before post".utf8) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "before post")
    }

    func testBackgroundWriteDoesNotBlockTheCaller() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = DraftDiskWriter()
        let start = Date()
        writer.write(to: url, durable: false) {
            Thread.sleep(forTimeInterval: 0.3)
            return Data("slow".utf8)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        writer.drain()
    }
}

final class ThreadReplyCountsTests: XCTestCase {
    private struct Note { let id: String; let parent: String? }

    func testCountsDirectRepliesPerParent() {
        let pool = [Note(id: "root", parent: nil), Note(id: "a", parent: "root"), Note(id: "b", parent: "root"),
                    Note(id: "c", parent: "a"), Note(id: "d", parent: "c")]
        let counts = ThreadReplyCounts.byParent(pool, parentId: \.parent)
        XCTAssertEqual(counts, ["root": 2, "a": 1, "c": 1])
        XCTAssertNil(counts["b"])
    }

    func testEmptyPool() {
        XCTAssertEqual(ThreadReplyCounts.byParent([Note](), parentId: \.parent), [:])
    }
}
