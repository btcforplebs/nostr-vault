import XCTest
import simd
@testable import MediaLogic

/// One rule for Low Power Mode: GIFs hold still and the globe turns only
/// under a finger (battery review 12-24, causes 6 and 7).
final class PowerSaveRuleTests: XCTestCase {
    func testGIFsAreUnchangedUntilPowerIsSaved() {
        XCTAssertTrue(PowerSaveRule.playsGIF(wanted: true, saving: false))
        XCTAssertFalse(PowerSaveRule.playsGIF(wanted: false, saving: false))
        XCTAssertFalse(PowerSaveRule.playsGIF(wanted: true, saving: true))
        XCTAssertTrue(PowerSaveRule.saves(lowPowerMode: true))
        XCTAssertFalse(PowerSaveRule.saves(lowPowerMode: false))
    }

    /// Runs the camera for `seconds` at 30 fps and says how far it turned.
    private func turned(_ c: inout GlobeCamera, from: Double, seconds: Double) -> Double {
        let before = c.orientation
        for i in 1...Int(seconds * 30) { c.step(dt: 1 / 30, now: from + Double(i) / 30, reduceMotion: false) }
        return (c.orientation * before.inverse).angle
    }

    private func webGlobe(saving: Bool) -> GlobeCamera {
        var c = GlobeCamera()
        c.keepsDrifting = true
        c.drifts = PowerSaveRule.globeDrifts(saving: saving)
        return c
    }

    func testTheGlobeTurnsByItselfOnlyWhenNotSaving() {
        var normal = webGlobe(saving: false)
        XCTAssertGreaterThan(turned(&normal, from: 100, seconds: 5), 0.1)
        XCTAssertTrue(normal.wantsFrames(now: 105, reduceMotion: false))
        var saving = webGlobe(saving: true)
        XCTAssertEqual(turned(&saving, from: 100, seconds: 5), 0, accuracy: 1e-6)
        XCTAssertFalse(saving.wantsFrames(now: 105, reduceMotion: false), "its clock sleeps")
    }

    func testSwitchingItOnMidSpinEasesToAStopAndOffResumes() {
        var c = webGlobe(saving: false)
        _ = turned(&c, from: 100, seconds: 5)
        c.drifts = PowerSaveRule.globeDrifts(saving: true)
        XCTAssertTrue(c.wantsFrames(now: 105, reduceMotion: false), "frames until it has stopped")
        _ = turned(&c, from: 105, seconds: 6)
        XCTAssertEqual(c.drift, 0)
        XCTAssertFalse(c.wantsFrames(now: 111, reduceMotion: false))
        c.drifts = PowerSaveRule.globeDrifts(saving: false)
        XCTAssertGreaterThan(turned(&c, from: 111, seconds: 5), 0.1)
    }

    func testAFingerStillTurnsItWhileSaving() {
        var c = webGlobe(saving: true)
        let before = c.orientation
        c.drag(dx: 100, dy: 0, at: 100)
        XCTAssertGreaterThan((c.orientation * before.inverse).angle, 0.4)
        c.flick(vx: 600, vy: 0, at: 100, reduceMotion: false)
        XCTAssertGreaterThan(turned(&c, from: 100, seconds: 1), 0.3)
        _ = turned(&c, from: 101, seconds: 6)
        XCTAssertFalse(c.wantsFrames(now: 107, reduceMotion: false), "and it stops after the flick")
    }

    /// Wiring: the views this package can't build all read the one rule.
    func testEveryoneAsksTheOneRule() throws {
        let globe = try AppSource.read("Views/TrustWeb/TrustGlobeCanvas.swift")
        XCTAssertEqual(globe.components(separatedBy: "scene.camera.drifts = PowerSaveRule.globeDrifts(").count, 3, "on appear and on change")
        let gif = try AppSource.read("Views/AnimatedImage.swift")
        XCTAssertTrue(gif.contains("PowerSaveRule.playsGIF(wanted: shouldAnimate"), "Mac")
        XCTAssertTrue(gif.contains("let plays = view.playsNow(wanted: shouldAnimate)"), "iPhone")
        XCTAssertTrue(gif.contains("view.show(image)"))
        XCTAssertTrue(try AppSource.read("Views/LoadCancellingImageView.swift").contains("PowerSaveRule.playsGIF("))
        XCTAssertTrue(try AppSource.read("Views/Sno/SnoStageView.swift").contains("PowerSaveMode.shared.isOn"))
        for view in ["Views/TrustWeb/TrustGlobeCanvas.swift", "Views/AnimatedImage.swift", "Views/Sno/SnoStageView.swift"] {
            XCTAssertFalse(try AppSource.read(view).contains("isLowPowerModeEnabled"), view)
        }
    }
}
