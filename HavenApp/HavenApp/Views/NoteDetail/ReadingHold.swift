import SwiftUI

/// Keeps a tapped note where it landed while posts load in above it. When the
/// note is laid out somewhere else, the page is scrolled by the same amount in
/// the same frame, with no animation, so nothing is seen to move.
///
/// Only a change of layout is made up for. When just the scroll offset
/// changed, somebody scrolled, and the note is held where that left it.
///
/// Only at rest. Under a finger, a coast or a tap's own move it holds nothing;
/// what would change heights waits for `MotionStage.whenResting`, and the place
/// is taken just before it runs.
@MainActor
final class ReadingHold {
    /// The mark at the note's top, on its container, which stays when the
    /// note in it changes.
    nonisolated static let note = "noteDetail.landing"

    /// Where the note's top is held, from the scroll view's top edge.
    private(set) var top: CGFloat?
    var viewportHeight: CGFloat = 0
    /// Puts the mark `id` at `anchorY` (`ScrollViewProxy.scrollTo`).
    var scroll: (_ id: String, _ anchorY: CGFloat) -> Void = { _, _ in }

    /// Top of the scroll content, from the scroll view's top edge.
    private var contentTop: CGFloat = 0
    /// Top of the note in the content's own space, which scrolling leaves alone.
    private var noteTop: CGFloat?
    /// A correction is on its way: it is reported a frame or two after it.
    private var isCorrecting = false
    private var corrections = 0

    /// The page is still: hold the note where it is now.
    func rest() {
        isCorrecting = false
        top = noteTop.map { contentTop + $0 }
    }

    /// A finger or a tap has the page.
    func release() {
        isCorrecting = false
        top = nil
    }

    /// The page was scrolled, by the correction or by someone else.
    func contentMoved(to newTop: CGFloat) {
        let step = newTop - contentTop
        contentTop = newTop
        if isCorrecting {
            if isInPlace { isCorrecting = false }
        } else {
            top = top.map { $0 + step }
        }
    }

    /// The note was laid out somewhere else.
    func noteMoved(to top: CGFloat) {
        noteTop = top
        keep()
    }

    private var isInPlace: Bool {
        guard let top, let noteTop else { return true }
        return abs(contentTop + noteTop - top) <= 0.5
    }

    private func keep() {
        guard let top, isCorrecting || !isInPlace else { return }
        isCorrecting = true
        corrections += 1
        let correction = corrections
        scroll(to: top)
        // The page can end before it gets there. Then this is where it is,
        // and it must not jump back when there is room later.
        DispatchQueue.main.asyncAfter(deadline: .now() + MotionStage.placeShows) { [weak self] in
            guard let self, isCorrecting, correction == corrections else { return }
            rest()
        }
    }

    /// Also for a move of our own that changes everything around the note:
    /// call it in that move's transaction, with the place from before it.
    func scroll(to top: CGFloat) {
        scroll(Self.note, TapLandingLine.scrollAnchorY(top: top, viewportHeight: viewportHeight))
    }
}
