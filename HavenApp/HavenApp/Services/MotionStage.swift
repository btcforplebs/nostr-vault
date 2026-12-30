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

    /// A scroll of ours that has nowhere to go is announced and never said to
    /// have ended. One that hasn't moved for this long is over.
    static let scrollIsOver: CFTimeInterval = 0.2

    /// The same for whoever only hears the scroll's phases (`ScrollMotion`):
    /// `still` is how long ago it was announced or last moved the list.
    static func scriptedScrollIsOver(still: CFTimeInterval) -> Bool { still > scrollIsOver }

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
    /// When the last opening tap's spring comes to rest.
    private var openingUntil: CFTimeInterval = 0
    /// When the last spring of any kind does: an opening, a fold, posts
    /// dropping in, a jump.
    private var movingUntil: CFTimeInterval = 0
    /// Until when a jump runs: only the list's place moves, so a finger that
    /// stops it ends it.
    private var jumpingUntil: CFTimeInterval = 0

    init(readerKeepsIt: Bool = false) {
        self.readerKeepsIt = readerKeepsIt
    }

    /// Seconds until the post a tap opens has come to rest; 0 when it has.
    /// Only that spring: a tap on the post while it runs is the second tap
    /// (`OpeningTapRule`), one during a fold or a jump isn't.
    func remaining(at now: CFTimeInterval) -> CFTimeInterval {
        max(0, openingUntil - now)
    }

    /// Seconds until the last move of any kind comes to rest; 0 when still.
    /// A finger ends a jump, but not heights that are still springing: those
    /// run to their end.
    func movingFor(at now: CFTimeInterval) -> CFTimeInterval {
        max(0, max(movingUntil, jumpingUntil) - now)
    }

    func isJumping(at now: CFTimeInterval) -> Bool { jumpingUntil > now }

    /// Heights change on a spring that isn't an opening: a fold, a drop-in.
    mutating func moved(at now: CFTimeInterval) {
        movingUntil = now + Self.settle
    }

    mutating func jumped(at now: CFTimeInterval) {
        jumpingUntil = now + Self.settle
    }

    /// Seconds since the last spring came to rest.
    func settledFor(at now: CFTimeInterval) -> CFTimeInterval { now - max(movingUntil, jumpingUntil) }

    /// A tap always runs.
    mutating func tapped(at now: CFTimeInterval) {
        openingUntil = now + Self.settle
        movingUntil = openingUntil
        jumpingUntil = 0
        tapHasIt = true
        if readerKeepsIt { readerHasIt = true }
    }

    /// The finger rests on the object, or is off it.
    mutating func finger(down: Bool) {
        fingerIsDown = down
        if down { jumpingUntil = 0 }
    }

    mutating func scrolling(_ on: Bool) {
        isScrolling = on
    }

    /// Nothing moves the object: no finger, no coast, no spring.
    func isResting(at now: CFTimeInterval) -> Bool {
        !fingerIsDown && !isScrolling && movingFor(at: now) <= 0
    }

    /// The finger moves the object.
    mutating func dragged() {
        finger(down: true)
        tapHasIt = false
        if readerKeepsIt { readerHasIt = true }
    }

    /// What an automatic move may do now.
    func automatic(at now: CFTimeInterval) -> Verdict {
        if readerHasIt { return .drop }
        return fingerIsDown || movingFor(at: now) > 0 ? .wait : .run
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
    /// Height-changing work waiting for the object to rest. Only the newest
    /// is kept.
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
    private var isRunningWork = false
    private var lastMovedAt: CFTimeInterval = 0
    /// Until when the object may turn up elsewhere because of us.
    private var placedUntil: CFTimeInterval = 0
    private var strayMoves = 0

    static let scrollIsOver = MotionLedger.scrollIsOver
    /// A place we give the object is reported a frame or two later.
    static let placeShows: CFTimeInterval = 0.1
    /// A spring's last fractions of a point come in after its clock ran out.
    static let springTail: CFTimeInterval = 0.3

    init(readerKeepsIt: Bool = false, now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() }) {
        ledger = MotionLedger(readerKeepsIt: readerKeepsIt)
        self.now = now
    }

    /// Seconds until the post a tap opens has come to rest; 0 when it has.
    var remaining: Double { ledger.remaining(at: now()) }

    /// One of our springs runs: an opening, a fold, a drop-in, a jump.
    var isMoving: Bool { movingFor > 0 }
    /// The list is on its way to somewhere else (`jump`).
    var isJumping: Bool { ledger.isJumping(at: now()) }
    private var movingFor: Double { ledger.movingFor(at: now()) }

    var fingerIsDown: Bool { ledger.fingerIsDown }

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
        setRestAlarm(after: movingFor)
    }

    /// Runs `change` as a move that isn't an opening, on the same spring: a
    /// fold, new posts dropping in. At once, like a tap: a second one turns
    /// the first around from where it is.
    func move(_ change: () -> Void) {
        ledger.moved(at: now())
        waitingMove = nil
        restMayHaveChanged()
        withAnimation(Motion.tapOpen, change)
        setRestAlarm(after: movingFor)
    }

    /// The reader asks for another place in the list (the Feed tab, a pill):
    /// `scroll` replaces whatever moves the list now, another jump included.
    /// Only a finger on the list goes before it; it then runs when that
    /// lifts, or not at all if it drags.
    func jump(_ scroll: @escaping () -> Void) {
        guard !ledger.fingerIsDown else {
            waitingMove = { [weak self] in self?.jump(scroll) }
            return
        }
        ledger.jumped(at: now())
        waitingMove = nil
        restMayHaveChanged()
        withAnimation(Motion.tapOpen, scroll)
        setRestAlarm(after: movingFor)
    }

    /// Nothing moves the object. A spring ends by the clock: asked in the
    /// moment between that and the alarm, this says so first (`onRest`), so
    /// whoever acts on the answer finds what is held already in place.
    var isResting: Bool {
        restMayHaveChanged()
        return ledger.isResting(at: now())
    }

    /// Runs `work` when nothing moves the object: at once when that is now.
    /// Every piece runs, in order: for what arrives from outside and has to
    /// be shown.
    func whenResting(_ work: @escaping () -> Void) {
        guard !isResting || !restingWork.isEmpty else { return work() }
        restingWork.append(work)
        setRestAlarm(after: max(movingFor, 0.05))
    }

    /// The same for work that stands in for what waited before it (a regroup
    /// of the whole list): only the newest runs, once, and first.
    func whenStill(_ work: @escaping () -> Void) {
        guard !isResting else {
            waitingWork = nil
            return work()
        }
        waitingWork = work
        setRestAlarm(after: max(movingFor, 0.05))
    }

    /// The object coasts or runs a scroll of ours, or has stopped.
    func scrolling(_ on: Bool) {
        if on { lastMovedAt = now() }
        ledger.scrolling(on)
        restMayHaveChanged()
        if on { setRestAlarm(after: max(movingFor, 0.1)) }
    }

    /// The object is somewhere else than a frame ago.
    ///
    /// Not every scroll is announced: a tap on the status bar, the Mac's
    /// scroll bar and Page Down only show up here. So a move at rest that we
    /// didn't make is the reader's. One alone can be the page getting
    /// shorter; two in a row are a scroll, if no more than `scrollIsOver`
    /// lies between them.
    func moved() {
        let now = now()
        if now - lastMovedAt > Self.scrollIsOver { strayMoves = 0 }
        lastMovedAt = now
        guard ledger.isResting(at: now), now > placedUntil, ledger.settledFor(at: now) > Self.springTail else {
            strayMoves = 0
            return
        }
        strayMoves += 1
        if strayMoves > 1 { nudged() }
    }

    /// We put the object somewhere without a spring, or its page was laid out
    /// anew: where it turns up next is not the reader's doing.
    func placed() { placedUntil = now() + Self.placeShows }

    /// The reader scrolls, and nothing will say when that ends: it is over
    /// once the object hasn't moved for a moment (`scrollIsOver`), a fling
    /// included.
    func nudged() {
        strayMoves = 0
        ledger.dragged()
        ledger.finger(down: false)
        waitingMove = nil
        scrolling(true)
    }

    /// Says so when the object left or reached rest, and runs what waited.
    func restMayHaveChanged() {
        guard !isRunningWork else { return }
        let resting = ledger.isResting(at: now())
        if resting != wasResting {
            wasResting = resting
            if resting { onRest() } else { onMove() }
        }
        guard resting else { return }
        isRunningWork = true
        if let work = waitingWork {
            waitingWork = nil
            work()
        }
        while ledger.isResting(at: now()), !restingWork.isEmpty { restingWork.removeFirst()() }
        isRunningWork = false
        // One of them can be a move itself (new posts that drop in).
        if wasResting, !ledger.isResting(at: now()) {
            wasResting = false
            onMove()
        }
    }

    /// The list is gone from the screen, with whatever finger or coast it had:
    /// nobody reports their end any more.
    func left() {
        ledger.scrolling(false)
        finger(down: false)
    }

    /// A spring ends by the clock, not by an event.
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
            if !ledger.isResting(at: now()) { setRestAlarm(after: max(movingFor, 0.1)) }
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
        guard !isMoving else { return setAlarm() }
        restMayHaveChanged()
        runWaitingMove()
    }

    private func runWaitingMove() {
        guard let move = waitingMove else { return }
        automatic(move)
    }

    private func setAlarm() {
        let wait = movingFor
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
