import SwiftUI

/// Keeps a thread card's end where it is on screen while "Show fewer" folds
/// the lines above it, and while a second tap takes that back.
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

    private var heights: [String: CGFloat] = [:]
    private var fold: ThreadFold?
    private var scroll: Scroll = { _ in }

    /// Before the card folds or unfolds. `contentTop`: the content's top on
    /// screen. `turnsAround`: a fold of ours may still run.
    func begin(_ rootId: String, isOpen: Bool, contentTop: CGFloat, turnsAround: Bool, scroll: @escaping Scroll) {
        self.scroll = scroll
        if turnsAround, fold?.rootId == rootId {
            fold?.turn(isOpen: isOpen, contentTop: contentTop)
        } else {
            fold = heights[rootId].map { ThreadFold(rootId: rootId, isOpen: isOpen, height: $0, contentTop: contentTop) }
            track = 1 - track
            start = tracks[track]
            startsOpen = !isOpen
        }
    }

    /// In the transaction that folds or unfolds the card.
    func run(isOpen: Bool) { tracks[track] = isOpen == startsOpen ? start : start + 1 }

    /// The fold is over, a finger has the list, or it is on its way
    /// somewhere else.
    func release() { fold = nil }

    func laidOut(_ rootId: String, height: CGFloat) {
        heights[rootId] = height
        guard fold?.rootId == rootId else { return }
        fold?.laidOut(height: height)
        fold?.contentTop.map(scroll)
    }

    fileprivate func stepped(_ track: Int, to value: CGFloat) {
        guard track == self.track, fold != nil else { return }
        fold?.folded = startsOpen ? value - start : 1 - (value - start)
        fold?.contentTop.map(scroll)
    }
}

/// Reports each frame of the transaction that folds a card. On the list, not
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

/// A card that is as tall for the list as it is drawn, on every frame of its
/// fold. SwiftUI gives the list the folded height at once, and a card that is
/// above the screen by that height is dropped in the middle of its fold.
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
