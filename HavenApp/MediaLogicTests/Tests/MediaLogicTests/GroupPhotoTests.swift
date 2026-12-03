import XCTest
@testable import MediaLogic

/// A group photo: the link on its own line after the words, and an imeta tag.
final class GroupPhotoTests: XCTestCase {
    private let url = URL(string: "https://blossom.example/abc.jpg")!

    func testContentIsWordsThenLinkAndSplitsBack() {
        let content = GroupPhoto.content(text: " look ", url: url)
        XCTAssertEqual(content, "look\nhttps://blossom.example/abc.jpg")
        let split = DMAttachment.split(content)
        XCTAssertEqual(split.text, "look")
        XCTAssertEqual(split.images, [url])
        XCTAssertEqual(GroupPhoto.content(text: "", url: url), url.absoluteString)
    }

    func testImetaFields() {
        XCTAssertEqual(GroupPhoto.imeta(url: url, mime: "image/jpeg", sha256: "ab", byteCount: 10, width: 4, height: 3),
                       ["imeta", "url https://blossom.example/abc.jpg", "m image/jpeg", "x ab", "size 10", "dim 4x3"])
        XCTAssertEqual(GroupPhoto.imeta(url: url, mime: "image/gif", sha256: "ab", byteCount: 0, width: nil, height: nil),
                       ["imeta", "url https://blossom.example/abc.jpg", "m image/gif", "x ab"])
    }
}
