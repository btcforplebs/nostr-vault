import CoreGraphics

/// The one line a tapped post's top lands on, in note detail and in the feed:
/// 20 pt under the top bar's buttons. Both screens' scroll views start at the
/// bar's edge, 10 pt below the buttons, so the line is `gap` under that edge.
/// One value on every device, orientation and window size, and not scaled
/// with Dynamic Type: larger text makes a post taller, not its top lower.
enum TapLandingLine {
    /// Points from the scroll view's top edge to the line.
    static let gap: CGFloat = 10

    /// `scrollTo` anchor y that puts a zero-height marker on the line. With
    /// a zero-height target the post's own height plays no part, so a short
    /// reply and a long one land in the same place.
    static func anchorY(viewportHeight: CGFloat, lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        guard viewportHeight > lineGap else { return 0 }
        return lineGap / viewportHeight
    }

    /// The line's distance from the scroll view's top edge when something
    /// floats over the top of the list, such as the feed's New Posts pill:
    /// `gap` under that float's bottom edge, so it never covers a tapped
    /// post's name. `floatBottom` is the float's bottom measured from the
    /// scroll view's top edge; 0 (nothing floating) gives the plain `gap`.
    static func lineGap(underFloatBottom floatBottom: CGFloat) -> CGFloat {
        max(gap, floatBottom + gap)
    }

    /// How far below a note's top the mark sits that the thread page puts in
    /// the middle of the screen, at most. A note shorter than the space under
    /// the line is centred by its own middle; a taller one would lose its top
    /// off the screen, so the cap leaves its top on the line.
    static func centre(viewportHeight: CGFloat, lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        max(0, (viewportHeight - lineGap) / 2)
    }

    /// Room over the posts above a tapped note, so a note near the top of the
    /// page can still come down to the middle: what they (`contentAbove`) don't
    /// fill themselves.
    static func topRoom(viewportHeight: CGFloat, noteHeight: CGFloat, contentAbove: CGFloat,
                        lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        let middle = centre(viewportHeight: viewportHeight, lineGap: lineGap)
        return max(0, middle - min(noteHeight / 2, middle) - contentAbove)
    }

    /// `scrollTo` anchor that puts a zero-height mark `top` points under the
    /// thread page's edge. That page's content starts `lineGap` down, and its
    /// anchors count from there; above the screen they are negative.
    static func scrollAnchorY(top: CGFloat, viewportHeight: CGFloat, lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        guard viewportHeight > lineGap else { return 0 }
        return (top - lineGap) / (viewportHeight - lineGap)
    }

    /// Room under the last row while a post is open, so one near the end of
    /// the list can still scroll up to the line: everything from the line to
    /// the bottom edge.
    static func bottomRoom(viewportHeight: CGFloat, lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        max(0, viewportHeight - lineGap)
    }

    /// The same room, less what already sits under the open post's top
    /// (`contentBelowTop`: from that top to where the room starts). Only the
    /// shortfall is added, so a long thread ends at its last reply instead of
    /// a screen of nothing. A negative measure means not laid out yet: full room.
    static func bottomRoom(viewportHeight: CGFloat, contentBelowTop: CGFloat,
                           lineGap: CGFloat = TapLandingLine.gap) -> CGFloat {
        let full = bottomRoom(viewportHeight: viewportHeight, lineGap: lineGap)
        guard contentBelowTop >= 0 else { return full }
        return max(0, full - contentBelowTop)
    }
}
