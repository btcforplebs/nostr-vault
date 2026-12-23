import SwiftUI

/// Keeps a thread card's end where it is on screen while "Show fewer" folds
/// the lines above it, and while a second tap takes that back.
///
/// SwiftUI lays the folded card out at once and only draws the lines on their
/// way there. A scroll animated beside that ran a frame or two ahead of them,
/// so the end swung out and back. Here the scroll follows the fold instead:
/// each frame of the card's own spring says how far it has come
/// (`FoldEndMark`), and the list is put where that leaves the end in place.
@MainActor
final class ThreadFoldHold {
    /// Puts the card's end mark at this height on screen.
    typealias Scroll = (_ y: CGFloat) -> Void

    /// Each long card's end in the list's content, as laid out.
    private var ends: [String: CGFloat] = [:]
    private var fold: ThreadFold?
    private var scroll: Scroll = { _ in }

    static func markId(for rootId: String) -> String { "thread-end-\(rootId)" }

    /// Before the card folds or unfolds. `contentTop`: the content's top on
    /// screen. `turnsAround`: a fold of ours may still run.
    func begin(_ rootId: String, isOpen: Bool, contentTop: CGFloat, turnsAround: Bool, scroll: @escaping Scroll) {
        self.scroll = scroll
        if turnsAround, fold?.rootId == rootId {
            fold?.turn(isOpen: isOpen, contentTop: contentTop)
        } else {
            fold = ends[rootId].map { ThreadFold(rootId: rootId, isOpen: isOpen, end: $0, contentTop: contentTop) }
        }
    }

    /// The fold is over, a finger has the list, or it is on its way
    /// somewhere else.
    func release() { fold = nil }

    func laidOut(_ rootId: String, end: CGFloat) {
        ends[rootId] = end
        guard fold?.rootId == rootId else { return }
        fold?.laidOut(end: end)
        fold?.markY.map(scroll)
    }

    func stepped(_ rootId: String, folded: CGFloat) {
        guard fold?.rootId == rootId else { return }
        fold?.folded = folded
        fold?.markY.map(scroll)
    }
}

/// A zero-height mark under a card's last reply and "Show fewer".
struct FoldEndMark: View {
    let rootId: String
    let isExpanded: Bool
    let hold: ThreadFoldHold

    var body: some View {
        Color.clear
            .frame(height: 0)
            .id(ThreadFoldHold.markId(for: rootId))
            .onGeometryChange(for: CGFloat.self) {
                $0.frame(in: .named(ThreadLineTops.contentSpace)).minY
            } action: { hold.laidOut(rootId, end: $0) }
            .modifier(Steps(folded: isExpanded ? 0 : 1) { hold.stepped(rootId, folded: $0) })
    }

    /// Reports each frame of the transaction that folds the card.
    private struct Steps: ViewModifier, Animatable {
        var folded: CGFloat
        let step: (CGFloat) -> Void
        nonisolated var animatableData: CGFloat {
            get { folded }
            set { folded = newValue }
        }
        func body(content: Content) -> some View {
            content.onChange(of: folded) { _, now in step(now) }
        }
    }
}
