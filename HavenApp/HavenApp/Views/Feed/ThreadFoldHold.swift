import SwiftUI

/// Moves the feed's list along with what opens and closes in it, frame by
/// frame: a tapped post goes straight to its place (`TapGlide`), and a thread
/// card's end stays where it is on screen while "Show fewer" folds the lines
/// above it, and while a second tap takes that back (`ThreadFold`).
///
/// SwiftUI lays the folded card out at once and only draws the lines on their
/// way there. A scroll animated beside that ran a frame or two ahead of them,
/// so the end swung out and back, and iOS 26.5 dropped a scroll asked for
/// along with the fold. Here the scroll follows the fold instead: each frame
/// of the card's own spring says how far it has come (`FoldSteps`), and the
/// list is put where that leaves the end in place.
@MainActor
final class ThreadFoldHold: ObservableObject {
    /// Puts the top of the list's content at this height on screen.
    typealias Scroll = (_ contentTop: CGFloat) -> Void

    /// What the folds' springs run on: each fold takes its track one further,
    /// and a turn takes it back. Two, so a second card's fold does not start
    /// in the middle of the first one's.
    @Published fileprivate private(set) var tracks: [CGFloat] = [0, 0]
    private var track = 0
    private var start: CGFloat = 0
    private var startsOpen = false
    /// Counts the moves, so an old one's end doesn't release a new one.
    private var moves = 0

    private var heights: [String: CGFloat] = [:]
    private var fold: ThreadFold?
    private var glide: TapGlide?
    /// The line `glide` names is not in the list as laid out: its card went
    /// too far off for a lazy list to build it.
    private var lineIsGone = false
    /// `glide` only keeps its line in place (`stay`): no spring moves or ends it.
    private var stays = false
    private var scroll: Scroll = { _ in }
    /// Runs once a move has come to its own end, not when something stops it.
    private var arrived: () -> Void = {}

    /// Before the card folds or unfolds. `contentTop`: the content's top on
    /// screen. `turnsAround`: a fold of ours may still run.
    func begin(_ rootId: String, isOpen: Bool, contentTop: CGFloat, turnsAround: Bool,
               scroll: @escaping Scroll, arrived: @escaping () -> Void) {
        self.scroll = scroll
        self.arrived = arrived
        glide = nil
        stays = false
        if turnsAround, fold?.rootId == rootId {
            fold?.turn(isOpen: isOpen, contentTop: contentTop)
        } else {
            fold = heights[rootId].map { ThreadFold(rootId: rootId, isOpen: isOpen, height: $0, contentTop: contentTop) }
            takeTrack()
            startsOpen = !isOpen
        }
    }

    private func takeTrack() {
        track = 1 - track
        start = tracks[track]
    }

    /// In the tap's transaction: the line `glide` names goes to its place.
    func run(_ glide: TapGlide, scroll: @escaping Scroll, arrived: @escaping () -> Void) {
        self.scroll = scroll
        self.arrived = arrived
        fold = nil
        stays = false
        self.glide = glide
        takeTrack()
        tracks[track] = start + 1
        releaseLater()
    }

    /// The line stays at this height on screen while the cards around it
    /// change, on the frame they do. By the proxy of the tap that opened it.
    func stay(_ lineId: String, at y: CGFloat, lineTop: CGFloat) {
        fold = nil
        arrived = {}
        glide = TapGlide(lineId: lineId, from: y, to: y, lineTop: lineTop)
        stays = true
        lineIsGone = false
        releaseLater(after: 2 * MotionStage.placeShows)
    }

    /// Whether the line to be held went out of the list's reach. The hold
    /// then lasts anew: the list has to go to its card first.
    func hasLost(_ lineId: String) -> Bool {
        guard lineIsGone, glide?.lineId == lineId else { return false }
        releaseLater(after: 2 * MotionStage.placeShows)
        return true
    }

    func lineGone(_ lineId: String) {
        if glide?.lineId == lineId { lineIsGone = true }
    }

    /// It is back, also when it came back to the very place it had: nothing
    /// says it moved then.
    func lineBack(_ lineId: String) {
        if glide?.lineId == lineId { lineIsGone = false }
    }

    func lineMoved(_ lineId: String, top: CGFloat) {
        guard glide?.lineId == lineId else { return }
        glide?.lineTop = top
        lineIsGone = false
        glide.map { scroll($0.contentTop) }
    }

    /// In the transaction that folds or unfolds the card.
    func run(isOpen: Bool) {
        tracks[track] = isOpen == startsOpen ? start : start + 1
        releaseLater()
    }

    /// Its last frame may never be reported, with the list gone or no
    /// animation at all: nothing is held for longer than a spring runs.
    private func releaseLater(after wait: Double = MotionLedger.settle + 2 * MotionStage.springTail) {
        moves += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, moves] in
            guard let self, self.moves == moves else { return }
            finish()
        }
    }

    private func finish() {
        guard glide != nil || fold != nil else { return }
        release()
        arrived()
    }

    /// The move is over, a finger has the list, or it is on its way
    /// somewhere else.
    func release() {
        fold = nil
        glide = nil
        stays = false
    }

    func laidOut(_ rootId: String, height: CGFloat) {
        heights[rootId] = height
        guard fold?.rootId == rootId else { return }
        fold?.laidOut(height: height)
        fold?.contentTop.map(scroll)
    }

    fileprivate func stepped(_ track: Int, to value: CGFloat) {
        guard track == self.track else { return }
        // The last frames of the tap before `stay` don't end it.
        guard !stays else { return }
        if glide != nil {
            glide?.progress = value - start
            glide.map { scroll($0.contentTop) }
        }
        if fold != nil {
            fold?.folded = startsOpen ? value - start : 1 - (value - start)
            fold?.contentTop.map(scroll)
        }
        // The spring's own end, not a clock's: started a few frames late, it
        // still brings the post all the way.
        if abs(value - tracks[track]) < 0.0001 { finish() }
    }
}

/// Reports each frame of the transaction that opens a post or folds a card. On the list, not
/// in the card: a lazy list stops updating a card that ends up above the screen.
struct FoldSteps: View {
    @ObservedObject var hold: ThreadFoldHold

    var body: some View {
        ForEach(hold.tracks.indices, id: \.self) { track in
            Color.clear
                .frame(width: 0, height: 0)
                .modifier(Steps(value: hold.tracks[track]) { hold.stepped(track, to: $0) })
        }
    }

    private struct Steps: ViewModifier, Animatable {
        var value: CGFloat
        let step: (CGFloat) -> Void
        nonisolated var animatableData: CGFloat {
            get { value }
            set { value = newValue }
        }
        func body(content: Content) -> some View {
            content.onChange(of: value) { _, now in step(now) }
        }
    }
}

/// A card, or a line in it, that is as tall for the list as it is drawn on
/// every frame of its fold. SwiftUI gives the list the new height at once: a
/// card above the screen by that height was dropped in the middle of its fold.
struct FoldingHeight: Layout {
    /// 0 is open, 1 is folded, in between it is on its way.
    private var folded: CGFloat
    private let isFolded: Bool

    init(isExpanded: Bool) {
        isFolded = !isExpanded
        folded = isExpanded ? 0 : 1
    }

    nonisolated var animatableData: CGFloat {
        get { folded }
        set { folded = newValue }
    }

    /// The card's last heights, open and folded.
    struct Heights { var open: CGFloat?, folded: CGFloat? }

    func makeCache(subviews: Subviews) -> Heights { Heights() }
    /// Kept: the height it had before is what a fold starts from.
    func updateCache(_ cache: inout Heights, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Heights) -> CGSize {
        guard let card = subviews.first else { return .zero }
        var size = card.sizeThatFits(proposal)
        if isFolded { cache.folded = size.height } else { cache.open = size.height }
        if let open = cache.open, let closed = cache.folded { size.height = open + (closed - open) * folded }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Heights) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
