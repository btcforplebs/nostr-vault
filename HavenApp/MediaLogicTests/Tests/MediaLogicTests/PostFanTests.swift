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

    // MARK: Picking by direction (Logen 2026-12-08)

    /// A slide of `length` points at `degrees` (0 = right, 90 = up).
    private func slide(_ degrees: CGFloat, _ length: CGFloat = 60) -> CGVector {
        let a = degrees * .pi / 180
        return CGVector(dx: length * cos(a), dy: -length * sin(a))
    }

    func testEachKindsOwnAngleLightsIt() {
        for left in [true, false] {
            for i in 0..<count {
                let a = PostFanLayout.angle(index: i, count: count, opensLeft: left)
                XCTAssertEqual(PostFanLayout.index(toward: slide(a), count: count, opensLeft: left), i)
                // A flick past it, far beyond the circles, still picks it.
                XCTAssertEqual(PostFanLayout.index(toward: slide(a, 600), count: count, opensLeft: left), i)
            }
        }
    }

    func testDeadZoneLightsNothing() {
        XCTAssertNil(PostFanLayout.index(toward: slide(90, PostFanLayout.deadZone - 1), count: count, opensLeft: true))
        XCTAssertNil(PostFanLayout.index(toward: .zero, count: count, opensLeft: false))
        XCTAssertEqual(PostFanLayout.index(toward: slide(90, PostFanLayout.deadZone), count: count, opensLeft: true), 0)
    }

    func testSlidingDownOrAwayCancels() {
        for left in [true, false] {
            XCTAssertNil(PostFanLayout.index(toward: slide(-90), count: count, opensLeft: left), "straight down")
        }
        // Down and toward the fan's far end, past the little dip allowed.
        XCTAssertNil(PostFanLayout.index(toward: slide(180 + PostFanLayout.belowLevel + 5), count: count, opensLeft: true))
        XCTAssertNil(PostFanLayout.index(toward: slide(-PostFanLayout.belowLevel - 5), count: count, opensLeft: false))
        // Away from the fan, toward the screen's near edge.
        XCTAssertNil(PostFanLayout.index(toward: slide(0), count: count, opensLeft: true))
        XCTAssertNil(PostFanLayout.index(toward: slide(180), count: count, opensLeft: false))
    }

    func testSlightLeansStillPickTheEndKinds() {
        // Up and a bit away from the fan: Note. Level with a small dip: the last kind.
        XCTAssertEqual(PostFanLayout.index(toward: slide(75), count: count, opensLeft: true), 0)
        XCTAssertEqual(PostFanLayout.index(toward: slide(105), count: count, opensLeft: false), 0)
        XCTAssertEqual(PostFanLayout.index(toward: slide(186), count: count, opensLeft: true), count - 1)
        XCTAssertEqual(PostFanLayout.index(toward: slide(-6), count: count, opensLeft: false), count - 1)
    }

    func testBloomStaggersOutFirstFirstAndFoldsBackInReverse() {
        XCTAssertEqual(PostFanLayout.openDelay(index: 0), 0)
        XCTAssertLessThan(PostFanLayout.openDelay(index: 0), PostFanLayout.openDelay(index: 1))
        XCTAssertEqual(PostFanLayout.closeDelay(index: count - 1, count: count), 0)
        XCTAssertGreaterThan(PostFanLayout.closeDelay(index: 0, count: count), PostFanLayout.closeDelay(index: 1, count: count))
        // The whole thing stays quick: the last kind starts within a quarter second.
        XCTAssertLessThanOrEqual(PostFanLayout.openDelay(index: count - 1), 0.25)
        XCTAssertLessThanOrEqual(PostFanLayout.closeDelay(index: 0, count: count), 0.25)
        XCTAssert((0.2...0.25).contains(PostFanLayout.dimFade))
    }
}
