import SwiftUI

/// Where the thread page puts the note it is about. One owner (`MotionStage`)
/// and two moves, never both:
///
/// - **Landing.** The opened note sits on the landing line, with the posts it
///   answers above. Placed without an animation whenever something above it
///   changes height, in the same frame, so it never travels. Refused from the
///   reader's first tap or drag on.
/// - **A tapped reply** goes to the centre of the screen, in one move with
///   everything that opens and closes (Logen 12-22).
///
/// Both aim at a mark on the note's container, not at the note: the container
/// stays when the note in it changes, so the target is never a view that is
/// only just arriving.
extension NoteDetailView {
    /// The scroll content's own space, which scrolling leaves alone.
    static let contentSpace = "noteDetailContent"
    static let landingMark = "noteDetail.landing"
    static let centreMark = "noteDetail.centre"

    /// The spinner counts: a note that dropped under it and then rose again
    /// would be the first thing seen.
    var hasContentAbove: Bool {
        !dynamicParents.isEmpty || (isLoadingParents && note.parentEventId != nil)
    }

    /// The opened note back on the landing line, unless the reader has the page.
    func landOnOpenedNote(_ proxy: ScrollViewProxy) {
        guard hasContentAbove else { return }
        stage.automatic { proxy.scrollTo(Self.landingMark, anchor: .top) }
    }

    /// A tapped reply, or a note above, becomes the note the page is about.
    func openReply(_ id: String, _ proxy: ScrollViewProxy) {
        guard id != focusedNoteId else { return }
        rowFrames.tapped(id, asLine: condensedReplies)
        stage.tap {
            centresNote = true
            focus(id)
            proxy.scrollTo(Self.centreMark, anchor: .center)
        }
    }

    /// You blocked the author of the reply in focus: back to the note you opened.
    func backToOpenedNote(_ proxy: ScrollViewProxy) {
        rowFrames.forget(note.id)
        stage.tap {
            centresNote = false
            focus(note.id)
            proxy.scrollTo(Self.landingMark, anchor: .top)
        }
    }

    /// The likes, reposts and zaps the page already has for the note come with
    /// it, so its card has its height from the first frame. What the relays
    /// add is asked for once the move is over.
    private func focus(_ id: String) {
        detailedReactions = perNoteReactions[id] ?? []
        detailedReposts = perNoteReposts[id] ?? []
        detailedZaps = perNoteZaps[id] ?? []
        focusedNoteId = id
    }

    /// The posts above are in. Unseen while the opened note is held on its
    /// line; a fade once the reader has the page, and never during their tap.
    func revealParents() {
        guard isLoadingParents else { return }
        guard stage.readerHasIt else {
            isLoadingParents = false
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + stage.remaining) {
            withAnimation(Motion.fade) { isLoadingParents = false }
        }
    }
}

extension View {
    /// What a tap scrolls to the middle of the screen, on the container of the
    /// note the page is about.
    func centreMark(viewportHeight: CGFloat) -> some View {
        background {
            NoteCentre(cap: TapLandingLine.centre(viewportHeight: viewportHeight)) {
                Color.clear.id(NoteDetailView.centreMark)
            }
        }
    }
}

/// Places its zero-height mark at the note's middle, or for a note too tall
/// to centre, where centring the mark puts the note's top on the landing line.
private struct NoteCentre: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for mark in subviews {
            mark.place(at: CGPoint(x: bounds.midX, y: bounds.minY + min(bounds.height / 2, cap)), anchor: .center,
                       proposal: ProposedViewSize(width: bounds.width, height: 0))
        }
    }
}
