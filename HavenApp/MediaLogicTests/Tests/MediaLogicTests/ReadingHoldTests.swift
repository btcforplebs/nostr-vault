import XCTest
@testable import MediaLogic

/// Posts loading in above a tapped note (review of #4065: 400 pt arriving
/// 150 ms after the tap left the note 230 pt under the centre).
@MainActor
final class ReadingHoldTests: XCTestCase {
    /// A thread page without a screen: posts above, the note, and a scroll
    /// view that reports back the way SwiftUI does.
    @MainActor private final class Page {
        let hold = ReadingHold()
        let stage: MotionStage
        var above: CGFloat = 100
        private(set) var contentTop: CGFloat = 10
        /// Every place the note was drawn, frame by frame.
        private(set) var drawn: [CGFloat] = []
        var noteOnScreen: CGFloat { contentTop + above }
        var end: CGFloat = 5000

        init(now: @escaping () -> CFTimeInterval) {
            stage = MotionStage(readerKeepsIt: true, now: now)
            hold.viewportHeight = 778
            hold.scroll = { [unowned self] _, y in
                stage.placed()
                scroll(noteTo: 10 + y * (778 - 10))
            }
            hold.onLayout = { [unowned self] in
                stage.restMayHaveChanged()
                stage.placed()
            }
            stage.onMove = { [hold] in hold.release() }
            stage.onRest = { [hold, unowned self] in
                if stage.readerHasIt { hold.rest(onNote: stage.tapHasIt) }
            }
            hold.contentMoved(to: contentTop)
            report()
        }

        /// The note is 200 pt tall, then the replies: `lateReplies` pt of new
        /// ones, then the one being read.
        var noteHeight: CGFloat = 200
        var lateReplies: CGFloat = 600
        private let row = ReadingHold.Token()
        var replyOnScreen: CGFloat { noteOnScreen + noteHeight + lateReplies }

        func report() {
            hold.noteMoved(to: CGRect(x: 0, y: above, width: 390, height: noteHeight))
            hold.sectionMoved(.below, to: above + noteHeight)
            hold.rowMoved("reply", to: CGRect(x: 0, y: lateReplies, width: 390, height: 150), in: .below, token: row)
        }

        /// A layout pass that changes something, and where the reply is drawn.
        func replyAfter(_ change: (Page) -> Void) -> CGFloat {
            change(self)
            report()
            let drawn = replyOnScreen
            hold.contentMoved(to: contentTop)
            return drawn
        }

        func scroll(noteTo top: CGFloat) { contentTop = max(top - above, -end) }

        func tapCentres(at top: CGFloat) {
            stage.tap { scroll(noteTo: top) }
            hold.contentMoved(to: contentTop)
        }

        /// The reader scrolls in a way SwiftUI has no phase for: a tap on the
        /// status bar, the Mac's scroll bar, Page Down.
        func readerScrolls(by step: CGFloat) {
            contentTop += step
            stage.moved()
            hold.contentMoved(to: contentTop)
        }

        /// One layout pass and the frame it draws.
        func load(_ height: CGFloat) {
            above += height
            report()
            drawn.append(noteOnScreen)
            hold.contentMoved(to: contentTop)
        }
    }

    private var clock: CFTimeInterval = 100
    private func page() -> Page { Page(now: { [unowned self] in clock }) }

    func testPostsArrivingMidMoveWaitAndThenDoNotMoveTheNote() {
        let page = page()
        page.tapCentres(at: 280)
        clock += 0.15
        page.stage.whenResting { page.load(400) }
        XCTAssertEqual(page.drawn, [], "nothing changes height during the move")
        clock += 0.31
        page.stage.restMayHaveChanged()
        XCTAssertEqual(page.drawn.count, 1)
        XCTAssertEqual(page.drawn[0], 280, accuracy: 0.01)
    }

    func testPostsArrivingAfterTheMoveDoNotMoveTheNote() {
        let page = page()
        page.tapCentres(at: 280)
        clock += 0.5
        page.stage.restMayHaveChanged()
        for height: CGFloat in [400, 30, 900, -200] {
            page.stage.whenResting { page.load(height) }
        }
        XCTAssertEqual(page.drawn.count, 4)
        for top in page.drawn { XCTAssertEqual(top, 280, accuracy: 0.01) }
    }

    /// A second tap 0.3 s in pushes the wait back with it.
    func testASecondTapPushesTheWaitBack() {
        let page = page()
        page.tapCentres(at: 280)
        page.stage.whenResting { page.load(400) }
        clock += 0.3
        page.tapCentres(at: 200)
        clock += 0.3
        page.stage.restMayHaveChanged()
        XCTAssertEqual(page.drawn, [])
        clock += 0.2
        page.stage.restMayHaveChanged()
        XCTAssertEqual(page.drawn[0], 200, accuracy: 0.01)
    }

    /// Between the spring's end by the clock and the alarm that says so
    /// (review of #4065: 1 ms after it, the note went from 280 to 680).
    func testPostsArrivingJustAfterTheMoveDoNotMoveTheNote() {
        for queued in [true, false] {
            let page = page()
            page.tapCentres(at: 280)
            clock += 0.451
            if queued { page.stage.whenResting { page.load(400) } } else { page.load(400) }
            XCTAssertEqual(page.drawn.last ?? 0, 280, accuracy: 0.01)
        }
    }

    // MARK: The reader scrolls, however they do it

    /// Every step stays where the reader put it, and posts that come in then
    /// don't bring the note back.
    func testAScrollNobodyAnnouncesIsNotUndone() {
        let page = page()
        page.tapCentres(at: 280)
        clock += 1
        page.stage.restMayHaveChanged()
        for step in 1...10 {
            clock += 0.016
            page.readerScrolls(by: 40)
            XCTAssertEqual(page.noteOnScreen, 280 + CGFloat(step) * 40, accuracy: 0.01)
        }
        XCTAssertFalse(page.stage.tapHasIt, "the reader has it now")
        XCTAssertFalse(page.stage.isResting)
        XCTAssertNil(page.hold.anchor)
    }

    /// One jump, such as Page Down without an animation: the note is held
    /// where that left it, not where the tap did.
    func testASingleJumpMovesThePlaceThatIsHeld() {
        let page = page()
        page.tapCentres(at: 280)
        clock += 1
        page.stage.restMayHaveChanged()
        page.readerScrolls(by: -600)
        XCTAssertEqual(page.noteOnScreen, -320, accuracy: 0.01)
        clock += 0.5
        page.load(400)
        XCTAssertEqual(page.noteOnScreen, -320, accuracy: 0.01)
    }

    /// Posts in and out again before the first correction is reported.
    func testTwoChangesInOneFrame() {
        let page = page()
        page.tapCentres(at: 280)
        clock += 1
        page.stage.restMayHaveChanged()
        page.above += 400
        page.report()
        page.above -= 400
        page.report()
        page.hold.contentMoved(to: page.contentTop)
        XCTAssertEqual(page.noteOnScreen, 280, accuracy: 0.01)
    }

    /// The page ends before the note gets there: it isn't pulled back later.
    func testGivesUpWhereThePageEnds() async throws {
        let page = page()
        page.tapCentres(at: 280)
        clock += 0.5
        page.stage.restMayHaveChanged()
        page.end = 100
        page.load(400)
        let reached = page.noteOnScreen
        XCTAssertGreaterThan(reached, 281)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try XCTUnwrap(page.hold.anchor?.top), reached, accuracy: 0.01)
    }

    /// Reading a reply after a drag: late replies, likes and posts above come in.
    func testAReplyBeingReadStaysAfterADrag() {
        let page = page()
        page.stage.dragged()
        page.scroll(noteTo: -700)
        page.hold.contentMoved(to: page.contentTop)
        let place = page.replyOnScreen
        XCTAssertEqual(place, 100)
        page.stage.finger(down: false)
        XCTAssertEqual(page.hold.anchor?.id, "reply")
        XCTAssertEqual(page.replyAfter { $0.lateReplies += 450 }, place, accuracy: 0.01)
        XCTAssertEqual(page.replyAfter { $0.noteHeight += 60 }, place, accuracy: 0.01)
        XCTAssertEqual(page.replyAfter { $0.above += 1400 }, place, accuracy: 0.01)
        XCTAssertEqual(page.replyAfter { $0.above -= 300; $0.lateReplies += 90; $0.noteHeight += 20 }, place, accuracy: 0.01)
    }

    /// Under a finger nothing is scrolled.
    func testNothingIsHeldUnderAFinger() {
        let page = page()
        page.stage.dragged()
        let before = page.contentTop
        _ = page.replyAfter { $0.lateReplies += 450 }
        XCTAssertNil(page.hold.anchor)
        XCTAssertEqual(page.contentTop, before)
    }

    /// A lazy row that scrolled off and back in the same place isn't measured
    /// again, and still has to be there to hold.
    func testARowThatComesBackCanBeHeld() {
        let hold = ReadingHold()
        let row = ReadingHold.Token()
        hold.viewportHeight = 778
        hold.sectionMoved(.below, to: 0)
        hold.rowMoved("reply", to: CGRect(x: 0, y: 50, width: 390, height: 150), in: .below, token: row)
        hold.rowGone("reply", token: row)
        hold.rest()
        XCTAssertNil(hold.anchor)
        hold.rowIsBack("reply", token: row)
        hold.rest()
        XCTAssertEqual(hold.anchor, ReadingAnchor(id: "reply", top: 50))
    }

    /// After a drag, a scroll nobody announces moves on from the reply that
    /// was held, and what comes in later holds the new place.
    func testAfterADragAnUnannouncedScrollIsNotUndone() {
        let page = page()
        page.stage.dragged()
        page.scroll(noteTo: -700)
        page.hold.contentMoved(to: page.contentTop)
        page.stage.finger(down: false)
        clock += 1
        page.stage.restMayHaveChanged()
        XCTAssertEqual(page.hold.anchor, ReadingAnchor(id: "reply", top: 100))
        for step in 1...5 {
            clock += 0.016
            page.readerScrolls(by: 30)
            XCTAssertEqual(page.replyOnScreen, 100 + CGFloat(step) * 30, accuracy: 0.01)
        }
        page.stage.scrolling(false)
        XCTAssertEqual(page.replyAfter { $0.lateReplies += 300 }, 250, accuracy: 0.01)
    }
}
