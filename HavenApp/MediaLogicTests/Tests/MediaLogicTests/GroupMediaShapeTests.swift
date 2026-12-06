import XCTest
@testable import MediaLogic

/// Group bubble media at its own shape (Logen 12-06): imeta `dim`, then the loaded size, never a square crop.
final class GroupMediaShapeTests: XCTestCase {
    private let blobHash = "996c5895c5578d856e32a55753e3a186b7b88076edc9845891e317aacc0b610d"

    func testAspectsReadDimPerUrl() {
        let tags = [["imeta", "url https://x.example/a.jpg", "dim 1200x800"],
                    ["imeta", "url https://x.example/b.jpg", "dim bogus"],
                    ["imeta", "dim 10x10"]]
        XCTAssertEqual(ChatMediaTypes.aspects(tags), ["https://x.example/a.jpg": 1.5])
    }

    func testBareBlobLinkFindsItsDimAfterTheExtensionIsAdded() {
        let bare = "https://blossom.example/\(blobHash)"
        let shown = URL(string: bare + ".mp4")!
        XCTAssertEqual(ChatMediaTypes.aspect(of: shown, in: [bare: 0.5625]), 0.5625)
        // A link that was never bare does not borrow its extensionless twin's shape.
        XCTAssertNil(ChatMediaTypes.aspect(of: URL(string: "https://x.example/a.jpg")!, in: ["https://x.example/a": 2]))
    }

    func testLandscapeFillsTheWidthAtItsShape() {
        let s = ChatMediaTypes.bubbleSize(aspect: 2, width: 300, maxHeight: 400)
        XCTAssertEqual(s.width, 300); XCTAssertEqual(s.height, 150)
    }

    func testTallPortraitNarrowsInsteadOfCropping() {
        let s = ChatMediaTypes.bubbleSize(aspect: 9.0 / 16.0, width: 300, maxHeight: 400)
        XCTAssertEqual(s.height, 400)
        XCTAssertEqual(s.width / s.height, 9.0 / 16.0, accuracy: 0.0001)
    }

    func testUnknownShapeIsASquareUntilLoaded() {
        let s = ChatMediaTypes.bubbleSize(aspect: nil, width: 300, maxHeight: 400)
        XCTAssertEqual(s.width, 300); XCTAssertEqual(s.height, 300)
    }

    func testGroupMessageCarriesItsDims() throws {
        let tags = [["h", "g1"], ["imeta", "url https://x.example/p.png", "m image/png", "dim 640x480"]]
        let event = GroupWireEvent(id: String(repeating: "1", count: 64), pubkey: String(repeating: "a", count: 64),
                                   createdAt: 1, kind: 9, tags: tags, content: "https://x.example/p.png")
        let ref = try GroupRef.make(relay: "wss://relay.example", groupId: "g1").get()
        let m = try XCTUnwrap(GroupMessage(event: event, ref: ref, me: ""))
        XCTAssertEqual(m.mediaAspects["https://x.example/p.png"] ?? 0, 4.0 / 3.0, accuracy: 0.0001)
    }
}
