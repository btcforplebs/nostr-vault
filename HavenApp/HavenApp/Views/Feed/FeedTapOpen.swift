import QuartzCore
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
@MainActor
enum FeedTapOpen {
    /// The feed list's stack, scroll view and floating pill together: the
    /// space the New Posts pill's bottom is measured in.
    static let stackSpace = "feedListStack"

    /// About how long `Motion.tapOpen` takes to come to rest.
    static let settle: CFTimeInterval = 0.45

    /// When the last tap's spring comes to rest, in `CACurrentMediaTime`.
    private static var movingUntil: CFTimeInterval = 0

    /// Seconds until the last tap's spring comes to rest; 0 when still.
    /// Work that would change heights in the list (a regroup) waits this
    /// long, so nothing moves the rows under the spring.
    static var remaining: Double { max(0, movingUntil - CACurrentMediaTime()) }

    /// Runs `change` as a tap's open: on the one spring, with the world held
    /// until it settles.
    static func run(_ change: () -> Void) {
        movingUntil = CACurrentMediaTime() + settle
        withAnimation(Motion.tapOpen, change)
    }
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
        // An open line above closes in this same motion. The scroll target is
        // read from the layout before that close, so aim lower by what it
        // gives back: the tapped line then lands on the line, not above it.
        let loss = threadLineTops.closingLoss(open: expandedNoteId, tapped: noteId)
        FeedTapOpen.run {
            // Folded bars come back on the same spring: the post lands under them.
            ChromeCollapse.shared.showInCallersAnimation()
            expandedNoteId = noteId
            guard height > 0 else { return }
            proxy.scrollTo(ThreadLineTops.anchorId(for: noteId),
                           anchor: UnitPoint(x: 0.5, y: (lineGap + loss) / height))
        }
    }
}

/// How a threaded line and the post it opens into trade places.
///
/// Both sit in one top-aligned stack that is clipped to its own (animating)
/// height. Opening: the post goes in underneath at once, and the line fades
/// out over it; the two share the header and text, so only the line's
/// thumbnail visibly leaves, and the rest of the post is revealed as the
/// height grows. Closing: the line fades back in over the post, which stays
/// until the spring ends while the height shrinks over it. Neither ever fades
/// from nothing, so the tapped post is never blank.
enum OpenLineSwap {
    /// The opened post: in at once, out only when the spring is done.
    static var openRow: AnyTransition {
        .asymmetric(insertion: .identity,
                    removal: .modifier(active: Stay(progress: 0), identity: Stay(progress: 1)))
    }

    /// The line: fades over the post both ways.
    static var line: AnyTransition { .opacity }

    /// Draws nothing different; animatable only so a removal lasts as long
    /// as the transaction's animation.
    private struct Stay: ViewModifier, Animatable {
        var progress: Double
        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }
        func body(content: Content) -> some View { content }
    }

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
