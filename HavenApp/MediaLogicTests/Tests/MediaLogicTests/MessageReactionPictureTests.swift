import XCTest
@testable import MediaLogic

/// A custom emoji reaction on a message loads its picture only when you or
/// someone you follow sent it.
final class MessageReactionPictureTests: XCTestCase {
    private let me = String(repeating: "a", count: 64), friend = String(repeating: "b", count: 64), stranger = String(repeating: "c", count: 64)

    private func chips(_ senders: [String], content: String = ":cat:", url: (String) -> String = { _ in "https://e.example/cat.png" }) -> [ReactionGrouping.Group] {
        var set = MessageReactionSet()
        let target = String(repeating: "1", count: 64)
        for (i, sender) in senders.enumerated() {
            set.insert(MessageReaction(id: String(format: "%064x", i + 1), pubkey: sender, content: content,
                                       tags: [["e", target], ["emoji", "cat", url(sender)]], createdAt: Int64(i))!)
        }
        return set.chips(on: target)
    }

    func testOnlyYoursOrAFollowsMayLoad() {
        XCTAssertFalse(chips([stranger])[0].pictureMayLoad(me: me, follows: [friend]))
        XCTAssertFalse(chips([stranger])[0].pictureMayLoad(me: me, follows: []), "follows not loaded yet")
        XCTAssertTrue(chips([friend])[0].pictureMayLoad(me: me, follows: [friend]))
        XCTAssertTrue(chips([me])[0].pictureMayLoad(me: me.uppercased(), follows: []))
        XCTAssertTrue(chips([stranger, friend])[0].pictureMayLoad(me: me, follows: [friend]), "the same picture, sent by a follow too")
        XCTAssertFalse(chips([friend], content: "🔥")[0].pictureMayLoad(me: me, follows: [friend]), "no picture to load")
    }

    /// The same name at another address is another reaction, judged by who sent it.
    func testAStrangersAddressIsNotAFollows() {
        let two = chips([friend, stranger]) { [stranger] in $0 == stranger ? "https://other.example/cat.png" : "https://e.example/cat.png" }
        XCTAssertEqual(two.count, 2)
        for chip in two {
            XCTAssertEqual(chip.pictureMayLoad(me: me, follows: [friend]), chip.custom?.url == "https://e.example/cat.png")
        }
    }

    func testALongNameFitsItsChip() {
        XCTAssertEqual(chips([stranger])[0].shortName, ":cat:")
        let long = ReactionGrouping.Group(emoji: ":" + String(repeating: "x", count: 900) + ":", reactorPubkeys: [stranger])
        XCTAssertEqual(long.shortName.count, 14)
    }

    func testChipsAndTheListUseTheRule() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HavenApp/Views/Components")
        func source(_ name: String) throws -> String { try String(contentsOf: views.appendingPathComponent(name), encoding: .utf8) }
        for (name, uses) in [("MessageReactionChips.swift", 1), ("MessageReactorsSheet.swift", 2)] {
            let text = try source(name)
            XCTAssertEqual(text.components(separatedBy: " MessageReactionGlyph(chip, me: me").count - 1, uses, name)
            for loads in [" ReactionGlyph(", "CustomEmojiImage("] { XCTAssertFalse(text.contains(loads), name) }
        }
        let glyph = try source("MessageReactionGlyph.swift")
        let gate = try XCTUnwrap(glyph.range(of: "if mayLoad {\n                    ReactionGlyph(chip.emoji, custom: custom"))
        let held = glyph[gate.upperBound...]
        for loads in ["custom: custom", "CustomEmojiImage(", "AsyncImage", "loadImages", "URLSession"] { XCTAssertFalse(held.contains(loads), loads) }
    }
}
