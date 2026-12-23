import SwiftUI
import XCTest
@testable import MediaLogic

/// The gold light behind a zap's ring. It is dark at both ends, so it only
/// shows if each frame works out its own strength.
final class ZapGlowTests: XCTestCase {
    private func strength(_ progress: CGFloat, still: Bool = false) -> Double {
        ZapGlow.strength(at: progress, isStill: still)
    }

    func testItIsDarkAtBothEndsAndPeaksAtHalfEarlyOn() {
        XCTAssertEqual(strength(0), 0, accuracy: 0.0001)
        XCTAssertEqual(strength(0.1), 0.25, accuracy: 0.0001)
        XCTAssertEqual(strength(0.2), 0.5, accuracy: 0.0001)
        XCTAssertEqual(strength(0.6), 0.25, accuracy: 0.0001)
        XCTAssertEqual(strength(1), 0, accuracy: 0.0001)
        let peak = stride(from: 0, through: 1, by: 0.01).map { strength($0) }.max()
        XCTAssertEqual(peak ?? 0, 0.5, accuracy: 0.0001)
    }

    func testTheSpringRunningPastTheEndsNeverLightsItAgain() {
        XCTAssertEqual(strength(1.05), 0)
        XCTAssertEqual(strength(-0.05), 0)
        XCTAssertEqual(strength(1.05, still: true), 0)
    }

    func testUnderReduceMotionItIsLitAtOnceAndOnlyFades() {
        XCTAssertEqual(strength(0, still: true), 0.5, accuracy: 0.0001)
        XCTAssertEqual(strength(0.5, still: true), 0.25, accuracy: 0.0001)
        XCTAssertEqual(strength(1, still: true), 0, accuracy: 0.0001)
    }

    /// The frame's progress reaches the glow through SwiftUI's own hook, and
    /// the burst draws this view rather than a strength of its own.
    func testTheGlowTakesEveryFramesProgress() throws {
        func animates<V: View & Animatable>(_ view: V) -> V.AnimatableData { view.animatableData }
        XCTAssertEqual(animates(ZapGlow(progress: 0.2, isStill: false)), 0.2)
        var glow = ZapGlow(progress: 0, isStill: false)
        glow.animatableData = 0.2
        XCTAssertEqual(glow.progress, 0.2)
        let burst = try MotionBarsSource.read("HavenApp/Views/Components/ZapBurstView.swift")
        XCTAssertTrue(burst.contains("ZapGlow(progress: progress, isStill: isStill)"))
    }
}
