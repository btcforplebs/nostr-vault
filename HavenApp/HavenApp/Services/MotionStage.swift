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
    /// The reader's last word was a tap, not a drag: where it put the object
    /// is where it stays.
    private(set) var tapHasIt = false
    /// The object coasts, or runs a scroll of ours.
    private(set) var isScrolling = false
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
        tapHasIt = true
        if readerKeepsIt { readerHasIt = true }
    }

    /// The finger rests on the object, or is off it.
    mutating func finger(down: Bool) {
        fingerIsDown = down
    }

    mutating func scrolling(_ on: Bool) {
        isScrolling = on
    }

    /// Nothing moves the object: no finger, no coast, no spring.
    func isResting(at now: CFTimeInterval) -> Bool {
        !fingerIsDown && !isScrolling && remaining(at: now) <= 0
    }

    /// The finger moves the object.
    mutating func dragged() {
        fingerIsDown = true
        tapHasIt = false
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
    /// Work that waits for full rest: every piece of it, in order.
    private var restingWork: [() -> Void] = []
    private var restAlarmIsSet = false
    /// The object was picked up, and came to rest again (before the work that
    /// waited for it runs).
    var onMove: () -> Void = {}
    var onRest: () -> Void = {}
    private var wasResting = true
    private var nudges = 0
    private var lastMovedAt: CFTimeInterval = 0

    /// A scroll of ours that has nowhere to go is announced and never said to
    /// have ended. One that hasn't moved for this long is over.
    static let scrollIsOver: CFTimeInterval = 0.2

    init(readerKeepsIt: Bool = false, now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() }) {
        ledger = MotionLedger(readerKeepsIt: readerKeepsIt)
        self.now = now
    }

    /// Seconds until the last tap's spring comes to rest; 0 when still.
    var remaining: Double { ledger.remaining(at: now()) }

    /// The reader has taken the object over (`readerKeepsIt`).
    var readerHasIt: Bool { ledger.readerHasIt }
    var tapHasIt: Bool { ledger.tapHasIt }

    /// Runs `change` as a tap's move: everything in it (what opens, what
    /// closes, the scroll, the bars) is one transaction on one spring.
    func tap(_ change: () -> Void) {
        ledger.tapped(at: now())
        waitingMove = nil
        restMayHaveChanged()
        withAnimation(Motion.tapOpen, change)
        setRestAlarm(after: remaining)
    }

    var isResting: Bool { ledger.isResting(at: now()) }

    /// Runs `work` when nothing moves the object: at once when that is now.
    /// Unlike `whenStill` it waits for a finger and a coast too, and nothing
    /// is dropped: for what arrives from outside and has to be shown.
    func whenResting(_ work: @escaping () -> Void) {
        guard !isResting || !restingWork.isEmpty else { return work() }
        restingWork.append(work)
        setRestAlarm(after: max(remaining, 0.05))
    }

    /// The object coasts or runs a scroll of ours, or has stopped.
    func scrolling(_ on: Bool) {
        if on { lastMovedAt = now() }
        ledger.scrolling(on)
        restMayHaveChanged()
        if on { setRestAlarm(after: max(remaining, 0.1)) }
    }

    /// The object is somewhere else than a frame ago.
    func moved() { lastMovedAt = now() }

    /// For systems that don't say when a scroll ends: it moved just now, and
    /// is at rest once it hasn't for a moment.
    func nudged() {
        nudges += 1
        let nudge = nudges
        scrolling(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, nudge == nudges else { return }
            finger(down: false)
            scrolling(false)
        }
    }

    /// Says so when the object left or reached rest, and runs what waited.
    func restMayHaveChanged() {
        let resting = isResting
        if resting != wasResting {
            wasResting = resting
            if resting { onRest() } else { onMove() }
        }
        guard resting else { return }
        while isResting, !restingWork.isEmpty { restingWork.removeFirst()() }
    }

    /// A tap's spring ends by the clock, not by an event.
    private func setRestAlarm(after wait: CFTimeInterval) {
        guard !restAlarmIsSet else { return }
        restAlarmIsSet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            restAlarmIsSet = false
            if ledger.isScrolling, !ledger.fingerIsDown, now() - lastMovedAt > Self.scrollIsOver {
                ledger.scrolling(false)
            }
            restMayHaveChanged()
            if !isResting { setRestAlarm(after: max(remaining, 0.1)) }
        }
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
        restMayHaveChanged()
        if !down { runWaitingMove() }
    }

    /// The finger is moving the object: whatever was waiting to move it is dropped.
    func dragged() {
        ledger.dragged()
        waitingMove = nil
        restMayHaveChanged()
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
