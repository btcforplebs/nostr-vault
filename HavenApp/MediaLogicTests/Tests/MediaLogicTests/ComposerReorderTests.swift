import XCTest
@testable import MediaLogic

/// The media organizer's order rule (plan NV_MEDIA_UPLOADER_PLAN_2026_12_10,
/// vectors 1-6): the strip shows the post order and the post order is the
/// strip. Each attachment owns one place in the note; dragging swaps which
/// attachment owns which place, and the words around the places stay put.
final class ComposerReorderTests: XCTestCase {
    /// A stand-in for `ComposerNote` with only what ordering reads: the text,
    /// each attachment's hosted link (nil while uploading) and its anchor.
    private struct Note {
        struct Item { var name: String; var link: String?; var anchor: Int? }
        var text: String
        var items: [Item]

        func slots(_ list: [Item]) -> [ComposerPlacement.Slot] {
            list.map { ComposerPlacement.slot(link: $0.link, anchor: $0.anchor, in: text) }
        }

        /// `ComposerNote.postOrder`.
        var strip: [String] { ComposerPlacement.slotOrder(slots(items)).map { items[$0].name } }

        /// `ComposerNote.move(fromOffsets:toOffset:)`, for one item.
        mutating func move(_ from: Int, to destination: Int) {
            let current = ComposerPlacement.slotOrder(slots(items)).map { items[$0] }
            var reordered = current
            let picked = reordered.remove(at: from)
            reordered.insert(picked, at: destination > from ? destination - 1 : destination)
            let newOrder = reordered.map { r in current.firstIndex { $0.name == r.name }! }
            let out = ComposerPlacement.reassign(slots(current), to: newOrder, in: text)
            text = out.text
            items = reordered.enumerated().map { k, item in
                var item = item
                item.anchor = out.anchors[k]
                return item
            }
        }

        /// `ComposerNote.place`: an upload lands and its link goes in at its
        /// anchor. Others on the same anchor and later in `items` go after it.
        mutating func land(_ name: String, link: String) {
            let i = items.firstIndex { $0.name == name }!
            let at = items[i].anchor ?? text.utf16.count
            let old = text
            let out = ComposerPlacement.insert(link, at: at, in: old)
            text = out.text
            items[i].link = link
            items[i].anchor = nil
            for j in items.indices where j != i {
                guard let a = items[j].anchor else { continue }
                items[j].anchor = (a == at && j > i) ? out.end : ComposerPlacement.shiftAnchor(a, old: old, new: text)
            }
        }

        /// What posts: the text with trailing links appended, and the imeta order.
        var posted: (content: String, imeta: [String]) {
            let content = ComposerPlacement.withUnplacedLinks(text, links: items.compactMap(\.link))
            let hosted = items.compactMap(\.link)
            return (content, ComposerPlacement.contentOrder(hosted, link: { $0 }, in: content))
        }
    }

    private let u1 = "https://x/1.jpg", u2 = "https://x/2.jpg", u3 = "https://x/3.jpg"

    // 1. Three photos picked into an empty box. Drag 3 to the front.
    func testDraggingTheLastPhotoToTheFrontPostsItFirst() {
        var note = Note(text: "\(u1)\n\(u2)\n\(u3)", items: [
            .init(name: "1", link: u1), .init(name: "2", link: u2), .init(name: "3", link: u3),
        ])
        XCTAssertEqual(note.strip, ["1", "2", "3"])
        note.move(2, to: 0)
        XCTAssertEqual(note.strip, ["3", "1", "2"])
        XCTAssertEqual(note.text, "\(u3)\n\(u1)\n\(u2)")
        XCTAssertEqual(note.posted.imeta, [u3, u1, u2])
    }

    func testDraggingTheFirstPhotoToTheEndPostsItLast() {
        var note = Note(text: "Walk\n\(u1)\n\(u2)\n\(u3)", items: [
            .init(name: "1", link: u1), .init(name: "2", link: u2), .init(name: "3", link: u3),
        ])
        note.move(0, to: 3)
        XCTAssertEqual(note.strip, ["2", "3", "1"])
        XCTAssertEqual(note.text, "Walk\n\(u2)\n\(u3)\n\(u1)")
    }

    // 2. Swap two photos placed between words: the words stay where they are.
    func testSwappingPlacedPhotosLeavesTheWords() {
        var note = Note(text: "Hello\n\(u1)\nworld\n\(u2)", items: [
            .init(name: "A", link: u1), .init(name: "B", link: u2),
        ])
        note.move(1, to: 0)
        XCTAssertEqual(note.text, "Hello\n\(u2)\nworld\n\(u1)")
        XCTAssertEqual(note.strip, ["B", "A"])
        XCTAssertEqual(note.posted.imeta, [u2, u1])
    }

    // 3. A is mid-text, B is trailing (its link was taken out of the text).
    func testATrailingPhotoDraggedFrontTakesTheMidTextPlace() {
        var note = Note(text: "Hello\n\(u1)\nworld", items: [
            .init(name: "A", link: u1), .init(name: "B", link: u2),
        ])
        XCTAssertEqual(note.strip, ["A", "B"])
        note.move(1, to: 0)
        XCTAssertEqual(note.text, "Hello\n\(u2)\nworld", "B takes A's place; A leaves the text")
        XCTAssertEqual(note.strip, ["B", "A"])
        XCTAssertEqual(note.posted.content, "Hello\n\(u2)\nworld\n\(u1)", "A posts at the end")
        XCTAssertEqual(note.posted.imeta, [u2, u1])
    }

    // 4. Reorder while B is still uploading: its anchor moves, its link lands there.
    func testAPhotoStillUploadingLandsInItsNewPlace() {
        // A is placed after "Hi"; B is anchored at the end of "Hi\nA\nbye".
        let start = "Hi\n\(u1)\nbye"
        var note = Note(text: start, items: [
            .init(name: "A", link: u1), .init(name: "B", link: nil, anchor: start.utf16.count),
        ])
        XCTAssertEqual(note.strip, ["A", "B"])
        note.move(1, to: 0)
        XCTAssertEqual(note.strip, ["B", "A"])
        XCTAssertEqual(note.text, "Hi\nbye\n\(u1)", "A moves to B's place at the end")
        note.land("B", link: u2)
        XCTAssertEqual(note.text, "Hi\n\(u2)\nbye\n\(u1)")
        XCTAssertEqual(note.strip, ["B", "A"])
        XCTAssertEqual(note.posted.imeta, [u2, u1])
    }

    func testPhotosUploadingTogetherFromOneAnchorLandInTheDraggedOrder() {
        // Three picked at once into "Look": all share the anchor at the end.
        var note = Note(text: "Look", items: [
            .init(name: "1", anchor: 4), .init(name: "2", anchor: 4), .init(name: "3", anchor: 4),
        ])
        note.move(2, to: 0)
        XCTAssertEqual(note.strip, ["3", "1", "2"])
        // They land one at a time, in pick order, each at its own anchor.
        note.land("1", link: u1)
        note.land("2", link: u2)
        note.land("3", link: u3)
        XCTAssertEqual(note.text, "Look\n\(u3)\n\(u1)\n\(u2)")
        XCTAssertEqual(note.strip, ["3", "1", "2"])
    }

    // 5. The author moves links in the text: the strip re-sorts to match.
    func testTheStripFollowsTheTextWhenLinksAreMovedByHand() {
        var note = Note(text: "\(u1)\n\(u2)\n\(u3)", items: [
            .init(name: "1", link: u1), .init(name: "2", link: u2), .init(name: "3", link: u3),
        ])
        note.text = "\(u2)\n\(u3)\n\(u1)" // cut and paste, or "Move to cursor"
        XCTAssertEqual(note.strip, ["2", "3", "1"])
        XCTAssertEqual(note.posted.imeta, [u2, u3, u1])
    }

    // 6. Remove the middle one: the others keep their order, its line goes.
    func testRemovingTheMiddlePhotoKeepsTheOthersInOrder() {
        var note = Note(text: "Hi\n\(u1)\n\(u2)\n\(u3)", items: [
            .init(name: "1", link: u1), .init(name: "2", link: u2), .init(name: "3", link: u3),
        ])
        note.text = ComposerPlacement.remove(u2, from: note.text)
        note.items.remove(at: 1)
        XCTAssertEqual(note.text, "Hi\n\(u1)\n\(u3)")
        XCTAssertEqual(note.strip, ["1", "3"])
    }

    func testAMoveOntoItselfChangesNothing() {
        let slots = [ComposerPlacement.Slot(link: u1, position: 0), .init(link: u2, position: 16)]
        let text = "\(u1)\n\(u2)"
        let out = ComposerPlacement.reassign(slots, to: [0, 1], in: text)
        XCTAssertEqual(out.text, text)
        XCTAssertEqual(out.anchors, [nil, nil])
    }
}
