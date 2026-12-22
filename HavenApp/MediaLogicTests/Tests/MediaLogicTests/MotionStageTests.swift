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
        XCTAssertEqual(ran, 0)
        clock += 1
        stage.settleIfStill()
        XCTAssertEqual(ran, 1)
    }
}
