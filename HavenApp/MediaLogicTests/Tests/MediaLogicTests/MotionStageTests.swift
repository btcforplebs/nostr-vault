import XCTest
@testable import MediaLogic

/// The move rules every animated object follows (`MotionStage`).
@MainActor
final class MotionStageTests: XCTestCase {
    private var clock: CFTimeInterval = 100

    private func stage(readerKeepsIt: Bool = false) -> MotionStage {
        MotionStage(readerKeepsIt: readerKeepsIt, now: { [unowned self] in clock })
    }

    // MARK: A tap

    func testATapRunsAtOnceAndHoldsTheWorldUntilItSettles() {
        let stage = stage()
        var ran = 0
        stage.tap { ran += 1 }
        XCTAssertEqual(ran, 1)
        XCTAssertEqual(stage.remaining, 0.45, accuracy: 0.001)
        clock += 0.45
        XCTAssertEqual(stage.remaining, 0, accuracy: 0.001)
    }

    /// A second tap takes over, and the hold is counted from it.
    func testASecondTapTakesOverAndRestartsTheHold() {
        let stage = stage()
        var order: [String] = []
        stage.tap { order.append("first") }
        clock += 0.3
        stage.tap { order.append("second") }
        XCTAssertEqual(order, ["first", "second"])
        XCTAssertEqual(stage.remaining, 0.45, accuracy: 0.001)
    }

    // MARK: Automatic moves

    func testAnAutomaticMoveRunsWhenNothingElseMoves() {
        var ran = 0
        stage().automatic { ran += 1 }
        XCTAssertEqual(ran, 1)
    }

    func testAnAutomaticMoveWaitsForATapToSettle() {
        let stage = stage()
        var ran = 0
        stage.tap {}
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 0)
        clock += 0.2
        stage.settleIfStill()
        XCTAssertEqual(ran, 0, "the spring is still running")
        clock += 0.3
        stage.settleIfStill()
        stage.settleIfStill()
        XCTAssertEqual(ran, 1)
    }

    func testOnlyTheNewestWaitingMoveRuns() {
        let stage = stage()
        var order: [Int] = []
        stage.tap {}
        stage.automatic { order.append(1) }
        stage.automatic { order.append(2) }
        clock += 1
        stage.settleIfStill()
        XCTAssertEqual(order, [2])
    }

    func testATapDropsAWaitingMove() {
        let stage = stage()
        var ran = 0
        stage.finger(down: true)
        stage.automatic { ran += 1 }
        stage.tap {}
        stage.finger(down: false)
        clock += 1
        stage.settleIfStill()
        XCTAssertEqual(ran, 0)
    }

    // MARK: The finger

    func testAnAutomaticMoveWaitsUnderARestingFinger() {
        let stage = stage()
        var ran = 0
        stage.finger(down: true)
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 0)
        stage.finger(down: false)
        XCTAssertEqual(ran, 1)
    }

    func testADragDropsAWaitingMove() {
        let stage = stage()
        var ran = 0
        stage.finger(down: true)
        stage.automatic { ran += 1 }
        stage.dragged()
        stage.finger(down: false)
        XCTAssertEqual(ran, 0)
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 1, "a later one may run: the feed isn't kept by the reader")
    }

    // MARK: The reader keeps it (a thread page)

    func testNothingAutomaticRunsAfterATapOnceTheReaderKeepsIt() {
        let stage = stage(readerKeepsIt: true)
        var ran = 0
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 1, "before the reader touches it")
        stage.tap {}
        stage.automatic { ran += 1 }
        clock += 10
        stage.settleIfStill()
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 1)
    }

    func testNothingAutomaticRunsAfterADragOnceTheReaderKeepsIt() {
        let stage = stage(readerKeepsIt: true)
        var ran = 0
        stage.dragged()
        stage.finger(down: false)
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 0)
    }

    func testATouchThatDoesNotMoveIsNotTakingOver() {
        let stage = stage(readerKeepsIt: true)
        var ran = 0
        stage.finger(down: true)
        stage.finger(down: false)
        stage.automatic { ran += 1 }
        XCTAssertEqual(ran, 1)
    }

    // MARK: Holding the world

    func testWorkRunsAtOnceWhenStill() {
        var ran = 0
        stage().whenStill { ran += 1 }
        XCTAssertEqual(ran, 1)
    }

    /// A regroup that came in mid-tap lands once, after the last tap's spring.
    func testWorkWaitsThroughASecondTapAndRunsOnce() {
        let stage = stage()
        var order: [Int] = []
        stage.tap {}
        stage.whenStill { order.append(1) }
        stage.whenStill { order.append(2) }
        clock += 0.4
        stage.tap {}
        clock += 0.1
        stage.settleIfStill()
        XCTAssertEqual(order, [], "the second tap is still moving")
        clock += 0.4
        stage.settleIfStill()
        stage.settleIfStill()
        XCTAssertEqual(order, [2])
    }

    /// The finger stops the scroll, but heights still spring to their end.
    func testAFingerDoesNotEndTheHold() {
        let stage = stage()
        var ran = 0
        stage.tap {}
        stage.whenStill { ran += 1 }
        stage.dragged()
        XCTAssertGreaterThan(stage.remaining, 0)
        stage.finger(down: false)
        XCTAssertEqual(ran, 0)
        clock += 1
        stage.settleIfStill()
        XCTAssertEqual(ran, 1)
    }

    /// A regroup waits for a finger and a fling too, then runs once.
    func testARegroupWaitsForAFingerAndAFling() {
        let stage = stage()
        var order: [Int] = []
        stage.finger(down: true)
        stage.whenStill { order.append(1) }
        stage.dragged()
        stage.whenStill { order.append(2) }
        stage.scrolling(true)
        stage.finger(down: false)
        XCTAssertEqual(order, [], "it still coasts")
        stage.scrolling(false)
        stage.scrolling(true)
        stage.scrolling(false)
        XCTAssertEqual(order, [2])
    }

    /// Nothing says a finger lifted once its list is gone.
    func testLeavingTheScreenEndsTheWait() {
        let stage = stage()
        var ran = 0
        stage.dragged()
        stage.whenStill { ran += 1 }
        stage.left()
        XCTAssertEqual(ran, 1)
    }

    /// Without any event, the clock alone runs what waited for a spring.
    func testWaitingWorkRunsByItself() async throws {
        let stage = MotionStage()
        var ran = 0
        stage.move {}
        stage.whenStill { ran += 1 }
        XCTAssertEqual(ran, 0)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(ran, 1)
    }

    // MARK: Folds, drop-ins and jumps

    func testAFoldHoldsTheWorldButIsNoOpening() {
        let stage = stage()
        var ran = 0
        stage.move { ran += 1 }
        XCTAssertEqual(ran, 1)
        XCTAssertTrue(stage.isMoving)
        XCTAssertFalse(stage.isResting)
        XCTAssertEqual(stage.remaining, 0, "a tap during it is not the second tap on an opening post")
        clock += 0.46
        XCTAssertTrue(stage.isResting)
    }

    /// The Feed tab twice: the second takes over at once, and the regroup
    /// lands once, after it.
    func testASecondJumpReplacesTheFirst() {
        let stage = stage()
        var log: [String] = []
        stage.jump { log.append("1") }
        stage.whenStill { log.append("regroup") }
        clock += 0.3
        stage.jump { log.append("2") }
        clock += 0.3
        stage.settleIfStill()
        XCTAssertEqual(log, ["1", "2"])
        XCTAssertEqual(stage.remaining, 0, "a jump is no opening")
        clock += 0.2
        stage.settleIfStill()
        stage.settleIfStill()
        XCTAssertEqual(log, ["1", "2", "regroup"])
    }

    func testAFingerEndsAJump() {
        let stage = stage()
        stage.jump {}
        XCTAssertTrue(stage.isJumping)
        stage.finger(down: true)
        XCTAssertFalse(stage.isJumping)
        stage.finger(down: false)
        XCTAssertTrue(stage.isResting)
    }

    func testAJumpWaitsForAFingerAndADragDropsIt() {
        let stage = stage()
        var ran = 0
        stage.finger(down: true)
        stage.jump { ran += 1 }
        XCTAssertEqual(ran, 0)
        stage.finger(down: false)
        XCTAssertEqual(ran, 1)
        clock += 1
        stage.finger(down: true)
        stage.jump { ran += 1 }
        stage.dragged()
        stage.finger(down: false)
        XCTAssertEqual(ran, 1)
    }

    // MARK: Rest: no finger, no coast, no spring

    func testRestingWorkWaitsForTheFingerAndTheCoastAndKeepsItsOrder() {
        let stage = stage(readerKeepsIt: true)
        var log: [String] = []
        stage.onMove = { log.append("move") }
        stage.onRest = { log.append("rest") }
        stage.dragged()
        stage.whenResting { log.append("a") }
        stage.whenResting { log.append("b") }
        stage.scrolling(true)
        stage.finger(down: false)
        XCTAssertEqual(log, ["move"], "it still coasts")
        stage.scrolling(false)
        XCTAssertEqual(log, ["move", "rest", "a", "b"])
        stage.whenResting { log.append("c") }
        XCTAssertEqual(log.last, "c")
    }

    /// A scroll of ours with nowhere to go is announced and never ends.
    func testAScrollThatNeverMovesIsOver() async throws {
        let stage = stage()
        var ran = false
        stage.scrolling(true)
        stage.whenResting { ran = true }
        clock += 0.1
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(ran)
        clock += 0.2
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(ran)
    }

    /// A finger's last drag event, then a fling with no word of its end.
    func testAnUnannouncedFlingRestsOnlyOnceItHasStopped() async throws {
        let stage = stage()
        var ran = false
        stage.nudged()
        stage.whenResting { ran = true }
        for _ in 0..<10 {
            clock += 0.05
            stage.moved()
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(ran, "it still moves, half a second after the last drag event")
        clock += 0.25
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(ran)
    }

    func testMovesOfOurOwnAreNotTheReaders() {
        let stage = stage(readerKeepsIt: true)
        stage.placed()
        stage.moved()
        stage.moved()
        XCTAssertFalse(stage.readerHasIt)
        clock += 0.2
        stage.moved()
        XCTAssertFalse(stage.readerHasIt, "one alone can be the page getting shorter")
        stage.moved()
        XCTAssertTrue(stage.readerHasIt)
    }

    /// Two shifts of the system, minutes apart, are not a scroll.
    func testStrayMovesFarApartAreNotTheReaders() {
        let stage = stage(readerKeepsIt: true)
        clock += 1
        for _ in 0..<3 {
            stage.moved()
            clock += 0.3
        }
        XCTAssertFalse(stage.readerHasIt)
        stage.moved()
        clock += 0.1
        stage.moved()
        XCTAssertTrue(stage.readerHasIt, "the scroll bar, dragged slowly")
    }

    /// What was asked for first runs first, also when a piece of it asks
    /// whether the object rests.
    func testAskingWhileWorkRunsKeepsTheOrder() {
        let stage = stage()
        var order: [Int] = []
        stage.finger(down: true)
        stage.whenResting { if stage.isResting { order.append(1) } }
        stage.whenResting { order.append(2) }
        stage.finger(down: false)
        XCTAssertEqual(order, [1, 2])
    }

    /// A tapped note is held in place until the reader drags, not touches.
    func testATapHasItUntilADrag() {
        let stage = stage(readerKeepsIt: true)
        XCTAssertFalse(stage.tapHasIt)
        stage.tap {}
        stage.finger(down: true)
        XCTAssertTrue(stage.tapHasIt)
        stage.dragged()
        XCTAssertFalse(stage.tapHasIt)
    }

    /// A scroll of ours that goes nowhere never reports its end. For taps it
    /// is over once it hasn't moved the list for as long as the stage waits.
    func testAScriptedScrollThatDoesNotMoveIsOver() {
        XCTAssertFalse(MotionLedger.scriptedScrollIsOver(still: 0))
        XCTAssertFalse(MotionLedger.scriptedScrollIsOver(still: 0.017), "moved a frame ago: still on its way")
        XCTAssertFalse(MotionLedger.scriptedScrollIsOver(still: MotionLedger.scrollIsOver))
        XCTAssertTrue(MotionLedger.scriptedScrollIsOver(still: 0.25))
        XCTAssertEqual(MotionStage.scrollIsOver, MotionLedger.scrollIsOver, "one number for both readers")
    }
}
