import SwiftUI
import XCTest
@testable import MediaLogic

final class KeyboardMoveTests: XCTestCase {
    func testKeyboardsOwnCurveIsItsSpring() {
        XCTAssertEqual(KeyboardMove(duration: 0.25, curve: 7).animation,
                       .spring(response: KeyboardMove.springResponse, dampingFraction: 1))
        XCTAssertEqual(KeyboardMove.springResponse, 0.344, accuracy: 0.001)
    }

    func testNamedCurvesKeepTheirLength() {
        XCTAssertEqual(KeyboardMove(duration: 0.3, curve: 0).animation, .easeInOut(duration: 0.3))
        XCTAssertEqual(KeyboardMove(duration: 0.3, curve: 1).animation, .easeIn(duration: 0.3))
        XCTAssertEqual(KeyboardMove(duration: 0.3, curve: 2).animation, .easeOut(duration: 0.3))
        XCTAssertEqual(KeyboardMove(duration: 0.3, curve: 3).animation, .linear(duration: 0.3))
    }

    func testNoTravelNoAnimation() {
        XCTAssertNil(KeyboardMove(duration: 0, curve: 7).animation)
        XCTAssertEqual(KeyboardMove(duration: 0, curve: 7, height: -4).height, 0)
    }
}
