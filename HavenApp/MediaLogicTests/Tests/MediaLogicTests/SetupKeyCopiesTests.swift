import XCTest
@testable import MediaLogic

final class SetupKeyCopiesTests: XCTestCase {
    private var folder: URL!
    private var copies: SetupKeyCopies { SetupKeyCopies(url: folder.appendingPathComponent(SetupKeyCopies.fileName)) }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testKeepsEveryReplacedKeyOnce() throws {
        XCTAssertEqual(try copies.entries(), [])
        try copies.add(npub: "npub1a", ncryptsec: "ncryptsec1a", now: Date(timeIntervalSince1970: 5))
        try copies.add(npub: "npub1b", ncryptsec: "ncryptsec1b")
        try copies.add(npub: "npub1a", ncryptsec: "ncryptsec1a")
        let all = try copies.entries()
        XCTAssertEqual(all.map(\.ncryptsec), ["ncryptsec1a", "ncryptsec1b"])
        XCTAssertEqual(all.first, .init(npub: "npub1a", ncryptsec: "ncryptsec1a", savedAt: 5))
    }

    func testAPlainKeyIsNeverWritten() {
        for plain in ["nsec1secret", String(repeating: "a", count: 64), ""] {
            XCTAssertThrowsError(try copies.add(npub: "npub1a", ncryptsec: plain))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.url.path))
    }

    /// A copies file that would not load may hold the only copy of a key.
    func testAnUnreadableFileIsMovedAsideNotWrittenOver() throws {
        try Data("half a fi".utf8).write(to: copies.url)
        try copies.add(npub: "npub1a", ncryptsec: "ncryptsec1a")
        XCTAssertEqual(try copies.entries().count, 1)
        let aside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("unreadable-") }
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(aside), encoding: .utf8), "half a fi")
    }

    /// No copy on disk: the caller must hear about it and replace nothing.
    func testAFailedCopyThrows() throws {
        let missing = SetupKeyCopies(url: folder.appendingPathComponent("gone/copies.json"))
        XCTAssertThrowsError(try missing.add(npub: "npub1a", ncryptsec: "ncryptsec1a"))
    }
}
