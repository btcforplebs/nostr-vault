import CoreGraphics
import XCTest
@testable import MediaLogic

final class PostFanTests: XCTestCase {
    private let all = PostFanKind.allCases
    private var count: Int { all.count }

    func testNoteIsFirstAndEveryKindIsAComposerThatExists() {
        XCTAssertEqual(all.first, .note)
        XCTAssertEqual(all.map(\.title), ["Note", "diVine", "Poll", "Article", "Sell", "Recipe"])
        // Every kind but Note maps onto ModeComposer by raw value.
        XCTAssertEqual(Set(all.dropFirst().map(\.rawValue)),
                       ["divine", "article", "recipe", "listing", "poll"])
    }

    func testFanIsAQuarterTurnStartingStraightUp() {
        XCTAssertEqual(PostFanLayout.angle(index: 0, count: count, opensLeft: true), 90)
        XCTAssertEqual(PostFanLayout.angle(index: count - 1, count: count, opensLeft: true), 180)
        XCTAssertEqual(PostFanLayout.angle(index: count - 1, count: count, opensLeft: false), 0)
    }

    func testNoteSitsStraightAboveTheButton() {
        let note = PostFanLayout.offset(index: 0, count: count, opensLeft: true)
        XCTAssertEqual(note.dx, 0, accuracy: 0.001)
        XCTAssertEqual(note.dy, -PostFanLayout.radius, accuracy: 0.001)
    }

    func testEveryItemIsOnTheCircleAndOnTheOpeningSide() {
        for opensLeft in [true, false] {
            for i in 0..<count {
                let o = PostFanLayout.offset(index: i, count: count, opensLeft: opensLeft)
                XCTAssertEqual(hypot(o.dx, o.dy), PostFanLayout.radius, accuracy: 0.001)
                XCTAssertLessThanOrEqual(o.dy, 0.001, "never below the button")
                if i > 0 { XCTAssertTrue(opensLeft ? o.dx < 0 : o.dx > 0) }
            }
        }
    }

    func testNeighbouringCirclesNeverTouch() {
        for i in 1..<count {
            let a = PostFanLayout.offset(index: i - 1, count: count, opensLeft: true)
            let b = PostFanLayout.offset(index: i, count: count, opensLeft: true)
            XCTAssertGreaterThan(hypot(a.dx - b.dx, a.dy - b.dy), PostFanLayout.itemSide + 4)
        }
    }

    func testLabelsClearTheirOwnCircleAndEachOther() {
        let half = PostFanLayout.labelSize
        func box(_ i: Int) -> CGRect {
            let l = PostFanLayout.labelOffset(index: i, count: count, opensLeft: true)
            return CGRect(x: l.dx - half.width / 2, y: l.dy - half.height / 2,
                          width: half.width, height: half.height)
        }
        for i in 0..<count {
            let c = PostFanLayout.offset(index: i, count: count, opensLeft: true)
            let circle = CGRect(x: c.dx - PostFanLayout.itemSide / 2, y: c.dy - PostFanLayout.itemSide / 2,
                                width: PostFanLayout.itemSide, height: PostFanLayout.itemSide)
            XCTAssertFalse(box(i).intersects(circle), "label \(i) on its circle")
            if i > 0 { XCTAssertFalse(box(i).intersects(box(i - 1)), "labels \(i - 1) and \(i) overlap") }
        }
    }

    func testOpensTowardTheWiderSide() {
        XCTAssertTrue(PostFanLayout.opensLeft(buttonMidX: 340, screenMidX: 200))
        XCTAssertFalse(PostFanLayout.opensLeft(buttonMidX: 60, screenMidX: 200))
    }
}
