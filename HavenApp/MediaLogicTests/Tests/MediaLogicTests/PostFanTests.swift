import CoreGraphics
import XCTest
@testable import MediaLogic

final class PostFanTests: XCTestCase {
    private let all = PostFanKind.allCases
    private var count: Int { all.count }

    func testNoteIsFirstAndEveryKindIsAComposerThatExists() {
        XCTAssertEqual(all.first, .note)
        XCTAssertEqual(all.map(\.title), ["Note", "Poll", "Article", "Sell", "Recipe", "Song", "Episode"])
        // Every kind but Note and the audio ones maps onto ModeComposer by raw value.
        XCTAssertEqual(Set(all.dropFirst().filter { $0.audioKind == nil }.map(\.rawValue)),
                       ["article", "recipe", "listing", "poll"])
        XCTAssertFalse(all.map(\.rawValue).contains("divine"), "diVine is off the fan")
    }

    func testSongAndEpisodeComeLastAndOpenTheAudioSheetOnTheirType() {
        XCTAssertEqual(Array(all.suffix(2)), [.song, .episode])
        XCTAssertEqual(PostFanKind.song.audioKind, .song)
        XCTAssertEqual(PostFanKind.episode.audioKind, .episode)
        XCTAssertEqual(all.filter { $0.audioKind != nil }, [.song, .episode])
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
            // The item is drawn as a circle, so measure to the circle, not
            // its bounding square: the label's nearest point keeps the gap.
            let c = PostFanLayout.offset(index: i, count: count, opensLeft: true)
            let b = box(i)
            let near = CGPoint(x: min(max(c.dx, b.minX), b.maxX), y: min(max(c.dy, b.minY), b.maxY))
            XCTAssertGreaterThanOrEqual(hypot(near.x - c.dx, near.y - c.dy),
                                        PostFanLayout.itemSide / 2 + PostFanLayout.labelGap - 0.001,
                                        "label \(i) on its circle")
            if i > 0 { XCTAssertFalse(box(i).intersects(box(i - 1)), "labels \(i - 1) and \(i) overlap") }
        }
    }

    func testOpensTowardTheWiderSide() {
        XCTAssertTrue(PostFanLayout.opensLeft(buttonMidX: 340, screenMidX: 200))
        XCTAssertFalse(PostFanLayout.opensLeft(buttonMidX: 60, screenMidX: 200))
    }
}
