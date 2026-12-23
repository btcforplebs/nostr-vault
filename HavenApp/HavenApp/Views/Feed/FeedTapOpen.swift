import SwiftUI

/// One tap, one motion: how a feed line opens in place (Logen 12-14,
/// RESEARCH NV_FEED_TAP_ANIMATION_REVIEW_2026_12_14).
///
/// A tap used to start seven motions from five drivers: an instant swap to
/// a differently laid-out post, an instant close above with a scroll to make
/// up for it, a fade from nothing, a spring glide one frame later, a second
/// spring on the bars, and regroups landing under all of it. Each was fine
/// alone; together they read as cut, blank, jump, slide, settle.
///
/// Now the open is one state change in one transaction on one spring
/// (`Motion.tapOpen`). In that transaction the tapped line opens, the open
/// one closes, the bars come back and the list scrolls the line to the
/// landing line, so SwiftUI moves all of it frame by frame on one curve from
/// one start frame. The opened row keeps the line's own layout
/// (`FeedNoteRow.lineDepth`) and is revealed through the line's growing
/// height (`OpenLineSwap`), so nothing under the finger is replaced.
///
/// The spring, and the hold on the world until it settles, are
/// `MotionStage.feed`'s.
enum FeedTapOpen {
    /// The feed list's stack, scroll view and floating pill together: the
    /// space the New Posts pill's bottom is measured in.
    static let stackSpace = "feedListStack"
}

extension FeedView {
    /// Opens `noteId` in place and brings its top to the landing line, both
    /// in the tap's one transaction. The line sits `gap` under the New Posts
    /// pill while that floats over the list (Logen 12-14: it covered the
    /// opened post's name).
    ///
    /// Moves only the list, not `scrolledNoteID`, so a layout switch still
    /// restores the row the reader was on.
    func openInPlace(_ noteId: String, proxy: ScrollViewProxy) {
        let height = threadLineTops.viewportHeight
        let lineGap = TapLandingLine.lineGap(underFloatBottom: showsNewPostsButton ? threadLineTops.floatBottom : 0)
        let hold = threadLineTops.foldHold
        hold.release()
        MotionStage.feed.tap {
            // Folded bars come back on the same spring: the post lands under them.
            ChromeCollapse.shared.showInCallersAnimation()
            expandedNoteId = noteId
            guard height > 0 else { return }
            if let lineTop = threadLineTops.contentTops[noteId] {
                hold.run(TapGlide(lineId: noteId, from: threadLineTops.contentTop + lineTop, to: lineGap, lineTop: lineTop),
                         scroll: placeList(proxy), arrived: restList(proxy, on: noteId))
                return
            }
            proxy.scrollTo(ThreadLineTops.anchorId(for: noteId),
                           anchor: UnitPoint(x: 0.5, y: TapLandingLine.anchorY(viewportHeight: height, lineGap: lineGap)))
        }
    }
}

/// How a threaded line and the post it opens into trade places.
///
/// Both sit in one top-aligned stack that is clipped to its own (animating)
/// height, and swap in one frame (`OpenSwap`): the header is the same in
/// both, the words are at their final place at once, and the card opens
/// downwards over the rest of the post, buttons last. Closing: the line is
/// back at once, and the rest of the post under it, words and picture, stays
/// until the height has shrunk over it.
enum OpenLineSwap {
    /// Clips to the stack's own height but not its width, so a reveal never
    /// spills over the next line while side overhangs (a zap burst) still
    /// show. A plain rectangle clip on padded bounds rather than a custom
    /// shape: on the sim it cut the frames dropped per tap.
    struct HeightClip: ViewModifier {
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 40)
                .clipped()
                .padding(.horizontal, -40)
        }
    }
}
