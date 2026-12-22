import SwiftUI

/// Keeps what the reader is looking at where it is while the thread page
/// fills in: posts above, late replies, likes and zaps. When the row they are
/// on is laid out somewhere else, the page is scrolled by the same amount in
/// the same frame, with no animation, so nothing is seen to move.
///
/// Only a change of layout is made up for. When just the scroll offset
/// changed, somebody scrolled, and the row is held where that left it.
///
/// Only at rest. Under a finger, a coast or a tap's own move it has no anchor
/// and does nothing; what would change heights waits for `MotionStage.whenResting`,
/// and the anchor is picked just before it runs.
@MainActor
final class ReadingHold {
    /// The note the page is about, as an anchor: its container, which stays
    /// when the note in it changes.
    nonisolated static let note = "noteDetail.landing"

    /// One drawn row. The same note can leave one place and arrive in another
    /// in one tap; only the newer one may take its entry away.
    final class Token {
        fileprivate var last: (frame: CGRect, section: Section)?
    }

    private(set) var anchor: ReadingAnchor?
    var viewportHeight: CGFloat = 0
    /// Puts the mark `id` at `anchorY` (`ScrollViewProxy.scrollTo`).
    var scroll: (_ id: String, _ anchorY: CGFloat) -> Void = { _, _ in }

    /// The page's two lists. A reply far down a lazy list isn't laid out any
    /// more once the list moves by a screen, so it can't say where it went.
    /// Its list always can: rows are measured inside their list, and the list
    /// on its own.
    enum Section: Hashable { case above, below }

    /// Top of the scroll content, from the scroll view's top edge.
    private var contentTop: CGFloat = 0
    /// In the content's own space, which scrolling leaves alone.
    private var noteFrame: CGRect?
    private var sectionTops: [Section: CGFloat] = [:]
    /// In their list's space.
    private var rows: [String: (frame: CGRect, section: Section, token: Token)] = [:]

    /// A correction is on its way: it is reported a frame or two after it.
    private var isCorrecting = false
    private var corrections = 0
    /// The page is about to be laid out differently, as far as it concerns
    /// what is held.
    var onLayout: () -> Void = {}

    /// The page is still: hold what is in view now.
    /// `onNote`: a tap put the note there, so it is the note whatever its size.
    func rest(onNote: Bool = false) {
        isCorrecting = false
        if onNote, let noteFrame {
            anchor = ReadingAnchor(id: Self.note, top: contentTop + noteFrame.minY)
            return
        }
        anchor = ReadingAnchor.pick(
            note: noteFrame.map { ReadingAnchor.Row(id: Self.note, top: contentTop + $0.minY, height: $0.height) },
            rows: rows.compactMap { id, row in
                topInContent(row.frame, row.section).map {
                    ReadingAnchor.Row(id: id, top: contentTop + $0, height: row.frame.height)
                }
            },
            viewportHeight: viewportHeight)
    }

    /// A finger or a tap has the page.
    func release() {
        isCorrecting = false
        anchor = nil
    }

    /// The page was scrolled, by the correction or by someone else.
    func contentMoved(to newTop: CGFloat) {
        let step = newTop - contentTop
        contentTop = newTop
        if isCorrecting {
            if isInPlace { isCorrecting = false }
        } else {
            anchor = anchor.map { ReadingAnchor(id: $0.id, top: $0.top + step) }
        }
    }

    func noteMoved(to frame: CGRect) {
        onLayout()
        noteFrame = frame
        keep()
    }

    func sectionMoved(_ section: Section, to top: CGFloat) {
        onLayout()
        sectionTops[section] = top
        keep()
    }

    func rowMoved(_ id: String, to frame: CGRect, in section: Section, token: Token) {
        // Not for every row a scroll brings in: those don't move the page.
        if let known = rows[id], known.frame != frame, anchor == nil || anchor?.id == id { onLayout() }
        token.last = (frame, section)
        rows[id] = (frame, section, token)
        if anchor?.id == id { keep() }
    }

    /// A row scrolled back into view. Its place hasn't changed since it left,
    /// so nothing else reports it again.
    func rowIsBack(_ id: String, token: Token) {
        guard rows[id] == nil, let last = token.last else { return }
        rows[id] = (last.frame, last.section, token)
    }

    func rowGone(_ id: String, token: Token) {
        guard rows[id]?.token === token, anchor?.id != id else { return }
        rows[id] = nil
    }

    private func topInContent(_ frame: CGRect, _ section: Section) -> CGFloat? {
        sectionTops[section].map { $0 + frame.minY }
    }

    /// Top of what is held, in the content's space.
    private func contentTop(of anchor: ReadingAnchor) -> CGFloat? {
        if anchor.id == Self.note { return noteFrame?.minY }
        return rows[anchor.id].flatMap { topInContent($0.frame, $0.section) }
    }

    private var isInPlace: Bool {
        guard let anchor, let top = contentTop(of: anchor) else { return true }
        return abs(contentTop + top - anchor.top) <= 0.5
    }

    private func keep() {
        guard let anchor, isCorrecting || !isInPlace else { return }
        isCorrecting = true
        corrections += 1
        let correction = corrections
        scroll(to: anchor)
        // The page can end before it gets there. Then this is where it is,
        // and it must not jump back when there is room later.
        DispatchQueue.main.asyncAfter(deadline: .now() + MotionStage.placeShows) { [weak self] in
            guard let self, isCorrecting, correction == corrections else { return }
            isCorrecting = false
            guard let held = self.anchor, let top = contentTop(of: held) else { return }
            self.anchor = ReadingAnchor(id: held.id, top: contentTop + top)
        }
    }

    /// Also for a move of our own that changes everything around the anchor:
    /// call it in that move's transaction, with the anchor from before it.
    ///
    /// The scroll aims at the note's mark, which is always laid out, wherever
    /// it has to be for the held row to be in its place.
    func scroll(to anchor: ReadingAnchor?) {
        guard let anchor, let top = contentTop(of: anchor), let noteFrame else { return }
        scroll(Self.note, TapLandingLine.scrollAnchorY(top: anchor.top - top + noteFrame.minY,
                                                       viewportHeight: viewportHeight))
    }
}

private struct ReadingHoldKey: EnvironmentKey {
    static let defaultValue: ReadingHold? = nil
}

extension EnvironmentValues {
    var readingHold: ReadingHold? {
        get { self[ReadingHoldKey.self] }
        set { self[ReadingHoldKey.self] = newValue }
    }
}

private struct HoldSectionKey: EnvironmentKey {
    static let defaultValue: ReadingHold.Section? = nil
}

extension EnvironmentValues {
    var holdSection: ReadingHold.Section? {
        get { self[HoldSectionKey.self] }
        set { self[HoldSectionKey.self] = newValue }
    }
}
