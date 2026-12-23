import QuartzCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The engine's spring (`Motion.tapOpen`), stepped by hand, for something a
/// finger may catch in the middle of a move.
///
/// SwiftUI keeps where an animated value is on screen to itself: read it
/// mid-spring and you get where it is heading, so a finger catching the bars
/// there made them jump to that end first. Here the value is always the one
/// on screen.
struct MoveSpring {
    /// `Motion.tapOpen`'s numbers (`MoveSpringTests` keeps them the same).
    static let spring = Spring(response: 0.36, dampingRatio: 0.92)

    private(set) var value: CGFloat
    /// Where it comes to rest; its own place when it is still.
    private(set) var target: CGFloat
    private var velocity: CGFloat = 0
    /// Reduce Motion: a plain ease of the same length, as `Motion` does.
    private var ease: (from: CGFloat, elapsed: Double)?

    init(_ value: CGFloat = 0) {
        self.value = value
        target = value
    }

    var isMoving: Bool { value != target }

    /// Heads for `target` from where it is, keeping the speed it has.
    mutating func aim(at target: CGFloat, reduced: Bool = false) {
        self.target = target
        ease = reduced ? (value, 0) : nil
        if reduced || value == target { velocity = 0 }
    }

    /// Puts it somewhere, still: a finger has it.
    mutating func place(at value: CGFloat) {
        self.value = value
        target = value
        velocity = 0
        ease = nil
    }

    mutating func step(by time: Double) {
        guard isMoving, time > 0 else { return }
        if let ease {
            let elapsed = ease.elapsed + time
            self.ease = (ease.from, elapsed)
            let part = min(1, elapsed / Self.spring.response)
            value = part >= 1 ? target : ease.from + (target - ease.from) * UnitCurve.easeInOut.value(at: part)
        } else {
            Self.spring.update(value: &value, velocity: &velocity, target: target, deltaTime: time)
            // Under a tenth of a point on a bar 60 points tall.
            if abs(target - value) < 0.001, abs(velocity) < 0.02 { place(at: target) }
        }
    }
}

/// Calls back once for each frame the screen draws, until stopped.
@MainActor
protocol FrameTicking: AnyObject {
    /// Given the seconds since the frame before.
    var onFrame: (Double) -> Void { get set }
    func start()
    func stop()
}

@MainActor
final class FrameTicker: NSObject, FrameTicking {
    var onFrame: (Double) -> Void = { _ in }
    private var link: CADisplayLink?
    private var last: CFTimeInterval?

    func start() {
        guard link == nil else { return }
        #if os(macOS)
        link = NSScreen.main?.displayLink(target: self, selector: #selector(frame))
        #else
        link = CADisplayLink(target: self, selector: #selector(frame))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        #endif
        guard let link else { return onFrame(1) } // No screen: straight to the end.
        // `.common`: a scrolling list doesn't hold it up.
        link.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        let time = link.targetTimestamp
        let passed = time - (last ?? link.timestamp)
        last = time
        onFrame(passed)
    }
}
