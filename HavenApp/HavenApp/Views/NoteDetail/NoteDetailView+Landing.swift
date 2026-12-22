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
    /// The scroll view itself, from its top edge.
    static let pageSpace = "noteDetailPage"
    static let landingMark = ReadingHold.note
    static let centreMark = "noteDetail.centre"

    /// The spinner counts: a note that dropped under it and then rose again
    /// would be the first thing seen.
    var hasContentAbove: Bool {
        !dynamicParents.isEmpty || (isLoadingParents && note.parentEventId != nil)
    }

    /// Until the reader's first tap or drag the landing keeps the opened note
    /// in place. From then on `ReadingHold` keeps what they are reading: the
    /// note they tapped, or after a drag whatever is in view.
    func holdReading(_ proxy: ScrollViewProxy) {
        hold.scroll = { [weak stage] id, y in
            stage?.placed()
            proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: y))
        }
        // First of all: a move that ended just now still has to say what is held.
        hold.onLayout = { [weak stage] in
            stage?.restMayHaveChanged()
            stage?.placed()
        }
        stage.onMove = { [hold] in hold.release() }
        stage.onRest = { [hold, weak stage] in
            if let stage, stage.readerHasIt { hold.rest(onNote: stage.tapHasIt) }
        }
    }

    /// The opened note back on the landing line, unless the reader has the page.
    func landOnOpenedNote(_ proxy: ScrollViewProxy) {
        guard hasContentAbove else { return }
        stage.automatic {
            stage.placed()
            proxy.scrollTo(Self.landingMark, anchor: .top)
        }
    }

    /// A tapped reply, or a note above, becomes the note the page is about.
    func openReply(_ id: String, _ proxy: ScrollViewProxy) {
        guard id != focusedNoteId else { return }
        rowFrames.tapped(id)
        centredNote.reset()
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

    /// Every row changes height. With the note in view it is one move around
    /// the note; further down the list, the row being read is held instead.
    func toggleCondensed() {
        if stage.isResting { hold.rest(onNote: stage.tapHasIt) }
        guard let kept = hold.anchor, kept.id == ReadingHold.note else {
            condensedReplies.toggle()
            return
        }
        stage.tap {
            condensedReplies.toggle()
            hold.scroll(to: kept)
        }
    }

    /// The posts above are in. No fade: it would change heights over several
    /// frames, and what is held in place is held in one.
    func revealParents() {
        stage.whenResting { isLoadingParents = false }
    }

    /// Posts above that are showing stay: a second ask doesn't hide them.
    func startLoadingParents() {
        if dynamicParents.isEmpty { isLoadingParents = true }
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
