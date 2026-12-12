import XCTest
@testable import MediaLogic

/// Another note can't pick which picture a link shows (Tron #3598 review).
final class MediaHintsMergeTests: XCTestCase {
    private func hint(_ fields: [String]) -> MediaHint {
        MediaHints.parse(imeta: ["imeta", "url https://h.example/a.jpg"] + fields)!.1
    }

    func testSameNoteTwiceKeepsItsHints() {
        let a = hint(["thumb https://h.example/a_t.jpg", "x \(String(repeating: "a", count: 64))", "size 100"])
        let merged = MediaHints.merge(a, a)
        XCTAssertEqual(merged.smallCopy, URL(string: "https://h.example/a_t.jpg"))
        XCTAssertEqual(merged.sha256, String(repeating: "a", count: 64))
        XCTAssertEqual(merged.bytes, 100)
        XCTAssertFalse(merged.disputed)
    }

    func testAnotherNotesThumbDropsTheSmallCopy() {
        let owner = hint(["thumb https://h.example/a_t.jpg", "dim 400x300"])
        let other = hint(["thumb https://evil.example/x.jpg"])
        let merged = MediaHints.merge(owner, other)
        XCTAssertNil(merged.smallCopy)
        XCTAssertTrue(merged.disputed)
        XCTAssertEqual(merged.aspectRatio, 400.0 / 300.0)
        // Stays dropped, whoever comes next.
        XCTAssertNil(MediaHints.merge(merged, owner).smallCopy)
    }

    func testAFakeSizeOrHashIsDropped() {
        let owner = hint(["size 1000"])
        let merged = MediaHints.merge(owner, hint(["size 99999999", "x \(String(repeating: "b", count: 64))"]))
        XCTAssertNil(merged.bytes)
        XCTAssertNil(merged.sha256)
    }

    func testAddingAThumbLaterIsADispute() {
        let merged = MediaHints.merge(hint(["dim 10x10"]), hint(["dim 10x10", "thumb https://evil.example/x.jpg"]))
        XCTAssertNil(merged.smallCopy)
    }
}
