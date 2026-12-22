import QuartzCore
import SwiftUI

/// Who may move an object, and when. The rules only, with the time passed
/// in, so they are tested without a screen; `MotionStage` runs them.
///
/// 1. **Finger first, then a tap, then automatic.** A drag drops a waiting
///    automatic move. A tap takes over from one. An automatic move never
///    interrupts a finger or a tap: it waits.
/// 2. **Hand off, don't stack.** A new move replaces the one before it.
/// 3. **Hold the world.** Work that changes heights waits for the last move
///    to settle.
struct MotionLedger {
    enum Verdict: Equatable { case run, wait, drop }

    /// About how long `Motion.tapOpen` takes to come to rest.
    static let settle: CFTimeInterval = 0.45

    /// The object belongs to the reader from their first tap or drag on it:
    /// automatic moves are refused from then on (a thread page's landing).
    let readerKeepsIt: Bool

    private(set) var fingerIsDown = false
    private(set) var readerHasIt = false
    /// When the last tap's spring comes to rest.
    private var movingUntil: CFTimeInterval = 0

    init(readerKeepsIt: Bool = false) {
        self.readerKeepsIt = readerKeepsIt
    }

    /// Seconds until the last move comes to rest; 0 when still. A finger
    /// doesn't end it: it stops the scroll, but heights that are still
    /// springing run to their end.
    func remaining(at now: CFTimeInterval) -> CFTimeInterval {
        max(0, movingUntil - now)
    }

    /// A tap always runs.
    mutating func tapped(at now: CFTimeInterval) {
        movingUntil = now + Self.settle
        if readerKeepsIt { readerHasIt = true }
    }

    /// The finger rests on the object, or is off it.
    mutating func finger(down: Bool) {
        fingerIsDown = down
    }

    /// The finger moves the object.
    mutating func dragged() {
        fingerIsDown = true
        if readerKeepsIt { readerHasIt = true }
    }

    /// What an automatic move may do now.
    func automatic(at now: CFTimeInterval) -> Verdict {
        if readerHasIt { return .drop }
        return fingerIsDown || remaining(at: now) > 0 ? .wait : .run
    }
}

/// The owner of one moving object: the feed's list, a thread page. Every
/// move of that object is asked for here, so two never run on it at once.
/// Grown from the feed tap (`FeedTapOpen`, Logen 12-14); its spring,
/// `Motion.tapOpen`, is the one everything here moves on.
///
/// SwiftUI retargets a spring that is still running when the same value is
/// animated again, so replacing a move needs no cancel: the new one starts
/// from where the object is.
@MainActor
final class MotionStage {
    /// The feed's list, its open post and the bars that come back with it.
    static let feed = MotionStage()

    private var ledger: MotionLedger
    private let now: () -> CFTimeInterval
    /// The automatic move waiting for its turn. Only the newest is kept.
    private var waitingMove: (() -> Void)?
    /// Height-changing work waiting for the object to be still. Only the
    /// newest is kept.
    private var waitingWork: (() -> Void)?
    private var alarmIsSet = false

    init(readerKeepsIt: Bool = false, now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() }) {
        ledger = MotionLedger(readerKeepsIt: readerKeepsIt)
        self.now = now
    }

    /// Seconds until the last tap's spring comes to rest; 0 when still.
    var remaining: Double { ledger.remaining(at: now()) }

    /// The reader has taken the object over (`readerKeepsIt`).
    var readerHasIt: Bool { ledger.readerHasIt }

    /// Runs `change` as a tap's move: everything in it (what opens, what
    /// closes, the scroll, the bars) is one transaction on one spring.
    func tap(_ change: () -> Void) {
        ledger.tapped(at: now())
        waitingMove = nil
        withAnimation(Motion.tapOpen, change)
    }

    /// A move the reader didn't ask for. `move` brings its own animation, or
    /// none to place something without travel. It runs now, waits for the
    /// finger or the tap to finish, or is dropped when the reader has taken
    /// the object over.
    func automatic(_ move: @escaping () -> Void) {
        switch ledger.automatic(at: now()) {
        case .run:
            waitingMove = nil
            move()
        case .wait:
            waitingMove = move
            setAlarm()
        case .drop:
            waitingMove = nil
        }
    }

    /// Runs `work` once the object is still: at once when it already is.
    func whenStill(_ work: @escaping () -> Void) {
        guard remaining > 0 else {
            waitingWork = nil
            work()
            return
        }
        waitingWork = work
        setAlarm()
    }

    /// The finger came down on the object, or left it.
    func finger(down: Bool) {
        ledger.finger(down: down)
        if !down { runWaitingMove() }
    }

    /// The finger is moving the object: whatever was waiting to move it is dropped.
    func dragged() {
        ledger.dragged()
        waitingMove = nil
    }

    /// Runs what waited, if the object is still. Its own alarm calls this;
    /// a tap meanwhile sets it back.
    func settleIfStill() {
        guard remaining <= 0 else { return setAlarm() }
        let work = waitingWork
        waitingWork = nil
        work?()
        runWaitingMove()
    }

    private func runWaitingMove() {
        guard let move = waitingMove else { return }
        automatic(move)
    }

    private func setAlarm() {
        let wait = remaining
        // Nothing is moving: a finger is what it waits for, and lifting it runs the move.
        guard wait > 0, !alarmIsSet else { return }
        alarmIsSet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            alarmIsSet = false
            settleIfStill()
        }
    }
}
