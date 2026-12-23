import SwiftUI

/// The height a tapped note was centred at. Likes that arrive under its text
/// make it taller; the room above must not shrink for that, or the note would
/// move up the screen.
final class CentredNote {
    private struct Page: Hashable {
        let width, viewport: CGFloat
    }
    private var heights: [Page: CGFloat] = [:]

    func height(now: CGFloat, width: CGFloat, viewport: CGFloat) -> CGFloat {
        let page = Page(width: width, viewport: viewport)
        if let height = heights[page] { return height }
        heights[page] = now
        return now
    }

    /// Another note is about to be centred.
    func reset() { heights = [:] }
}

/// The thread page's column: the posts above, the note the page is about, and
/// what is under it (exactly those three, in that order; any may be empty).
///
/// It adds the room that lets the note stand where it is sent, only the part
/// the thread itself doesn't fill, and in the same layout pass as the move
/// that needs it. Measured afterwards and added as state, the room came a
/// frame late and the move had already been cut short.
struct ThreadPageLayout: Layout {
    static let spacing: CGFloat = 12

    var viewportHeight: CGFloat
    /// Room below, so the note can reach the landing line.
    var reachesLine: Bool
    /// Room above, so the note can reach the middle of the screen.
    var reachesCentre: Bool
    /// The height the note had when it was centred.
    var centred: CentredNote
    /// Already under the last row, outside this layout.
    var bottomPadding: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: place(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tops = place(subviews, width: bounds.width).tops
        for (subview, top) in zip(subviews, tops) {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (tops: [CGFloat], height: CGFloat) {
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        guard heights.count == 3 else {
            assertionFailure("ThreadPageLayout takes three views")
            return (heights.map { _ in 0 }, heights.max() ?? 0)
        }
        let above = heights[0] > 0 ? heights[0] + Self.spacing : 0
        let room = reachesCentre
            ? TapLandingLine.topRoom(viewportHeight: viewportHeight,
                                     noteHeight: centred.height(now: heights[1], width: width, viewport: viewportHeight),
                                     contentAbove: above) : 0
        let note = room + above
        let below = note + heights[1] + (heights[2] > 0 ? Self.spacing : 0)
        let end = below + heights[2]
        let least = reachesLine ? note + TapLandingLine.bottomRoom(viewportHeight: viewportHeight) - bottomPadding : 0
        return ([room, note, below], max(end, least))
    }
}
