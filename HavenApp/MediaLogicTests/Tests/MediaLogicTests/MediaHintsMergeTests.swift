import XCTest
@testable import MediaLogic

/// Another note can't pick which picture a link shows (Tron #3598 review).
final class MediaHintsMergeTests: XCTestCase {
    private let link = URL(string: "https://h.example/a.jpg")!

    private func hint(_ fields: [String], author: String = "alice") -> MediaHint {
        var hint = MediaHints.parse(imeta: ["imeta", "url \(link.absoluteString)"] + fields)?.1 ?? MediaHint()
        hint.author = author
        return hint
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
        XCTAssertNil(MediaHints.merge(merged, owner).smallCopy)
    }

    func testAStrangersSameHintsStillDispute() {
        let owner = hint(["thumb https://h.example/a_t.jpg"])
        XCTAssertNil(MediaHints.merge(owner, hint(["thumb https://h.example/a_t.jpg"], author: "mallory")).smallCopy)
    }

    func testAFakeSizeOrHashIsDropped() {
        let merged = MediaHints.merge(hint(["size 1000"]), hint(["size 99999999", "x \(String(repeating: "b", count: 64))"]))
        XCTAssertNil(merged.bytes)
        XCTAssertNil(merged.sha256)
    }

    func testABareLinkOwnsItAgainstAStrangersImeta() {
        let store = MediaHints()
        store.register(tags: [], mediaURLs: [link], author: "alice")
        store.register(tags: [["imeta", "url \(link.absoluteString)", "thumb https://evil.example/x.jpg"]],
                       mediaURLs: [link], author: "mallory")
        XCTAssertNil(store.hint(for: link)?.smallCopy)
    }

    func testTheOwnersOwnImetaCounts() {
        let store = MediaHints()
        store.register(tags: [["imeta", "url \(link.absoluteString)", "thumb https://h.example/a_t.jpg"]],
                       mediaURLs: [link], author: "alice")
        XCTAssertEqual(store.hint(for: link)?.smallCopy, URL(string: "https://h.example/a_t.jpg"))
    }
}
