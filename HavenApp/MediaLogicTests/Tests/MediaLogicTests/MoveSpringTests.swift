import SwiftUI
import XCTest
@testable import MediaLogic

/// The engine's spring, stepped by hand for the bars.
final class MoveSpringTests: XCTestCase {
    private let frame = 1.0 / 120

    func testSameSpringAsTheEngine() throws {
        XCTAssertEqual(MoveSpring.spring.response, 0.36, accuracy: 0.0001)
        XCTAssertEqual(MoveSpring.spring.dampingRatio, 0.92, accuracy: 0.0001)
        let motion = try MotionBarsSource.read("HavenApp/Services/Motion.swift")
        XCTAssertTrue(motion.contains("static var tapOpen: Animation { spring(0.36, 0.92) }"))
    }

    func testComesToRestOnTheTarget() {
        var move = MoveSpring(1)
        move.aim(at: 0)
        var frames = 0
        while move.isMoving, frames < 600 { move.step(by: frame); frames += 1 }
        XCTAssertEqual(move.value, 0)
        XCTAssertLessThan(Double(frames) * frame, 0.7)
    }

    func testFollowsTheSpringItself() {
        var move = MoveSpring(0)
        move.aim(at: 1)
        for _ in 0..<12 { move.step(by: frame) }
        XCTAssertEqual(move.value, MoveSpring.spring.value(target: CGFloat(1), time: 0.1), accuracy: 0.0001)
    }

    func testTurningRoundStartsWhereItIs() {
        var move = MoveSpring(0)
        move.aim(at: 1)
        for _ in 0..<12 { move.step(by: frame) }
        let onScreen = move.value
        move.aim(at: 0)
        XCTAssertEqual(move.value, onScreen)
        move.step(by: frame)
        XCTAssertEqual(move.value, onScreen, accuracy: 0.08)
    }

    func testReducedIsAnEaseThatNeverOvershoots() {
        var move = MoveSpring(0)
        move.aim(at: 1, reduced: true)
        var last: CGFloat = 0
        for _ in 0..<50 {
            move.step(by: frame)
            XCTAssertGreaterThanOrEqual(move.value, last)
            XCTAssertLessThanOrEqual(move.value, 1)
            last = move.value
        }
        XCTAssertFalse(move.isMoving)
        XCTAssertEqual(move.value, 1)
    }

    func testLateFrameLandsAtTheEnd() {
        var move = MoveSpring(0)
        move.aim(at: 1)
        move.step(by: 3)
        XCTAssertEqual(move.value, 1)
        XCTAssertFalse(move.isMoving)
    }
}
