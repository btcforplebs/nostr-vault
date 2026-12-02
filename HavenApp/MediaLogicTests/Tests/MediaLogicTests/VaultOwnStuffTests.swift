import XCTest
@testable import MediaLogic

/// Vault search covers only your own stuff (Logen 2026-12-02): the notes
/// behind your reposts and likes are found from their pointers.
final class VaultOwnStuffTests: XCTestCase {
    private let a = String(repeating: "a", count: 64)
    private let b = String(repeating: "b", count: 64)

    /// NIP-25: the reacted-to note is the last `e` tag.
    func testLikePointsAtTheLastETag() {
        let tags = [["e", a], ["p", b], ["e", b.uppercased()]]
        XCTAssertEqual(VaultOwnStuff.targetID(tags: tags), b)
    }

    func testNoTargetWithoutAFullID() {
        XCTAssertNil(VaultOwnStuff.targetID(tags: [["e", "abc"], ["p", a]]))
        XCTAssertNil(VaultOwnStuff.targetID(tags: []))
    }

    func testRepostCarriesTheNote() {
        let json = #"{"id":"\#(a)","pubkey":"\#(b)","created_at":1700000000,"kind":1,"tags":[["t","nostr"]],"content":"hello vault","sig":"x"}"#
        let note = VaultOwnStuff.embedded(inRepost: json)
        XCTAssertEqual(note?.id, a)
        XCTAssertEqual(note?.pubkey, b)
        XCTAssertEqual(note?.createdAt, 1_700_000_000)
        XCTAssertEqual(note?.content, "hello vault")
        XCTAssertEqual(note?.tags, [["t", "nostr"]])
    }

    func testEmptyOrBrokenRepostCarriesNothing() {
        XCTAssertNil(VaultOwnStuff.embedded(inRepost: ""))
        XCTAssertNil(VaultOwnStuff.embedded(inRepost: "{not json"))
        XCTAssertNil(VaultOwnStuff.embedded(inRepost: #"{"id":"short","pubkey":"x","kind":1,"content":""}"#))
    }

    func testLikesAndRepostsAreThePointerKinds() {
        XCTAssertEqual(Set(VaultOwnStuff.pointerKinds), [6, 16, 7])
    }
}
