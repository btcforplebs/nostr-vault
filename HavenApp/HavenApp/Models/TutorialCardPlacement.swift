import CoreGraphics

/// Where a tutorial card sits and where its tail points, from the card's
/// measured height. Below the target when that is in the top half of the
/// screen, above it otherwise; on the other side when it only fits there.
/// Always whole on screen: a card that fits on neither side covers part of
/// its target (no tail then) instead of running off the edge, which put Next
/// or Skip out of reach. With no target: low and centred, no tail.
struct TutorialCardPlacement: Equatable {
    enum TailEdge { case top, bottom }
    struct Tail: Equatable {
        let edge: TailEdge
        /// The tip's x, from the card's leading edge.
        let x: CGFloat
    }

    static let maxWidth: CGFloat = 340
    static let margin: CGFloat = 16
    /// Closest a card comes to the top and bottom of the screen.
    static let edgeMargin: CGFloat = 8
    /// The ring's outset plus a little air, so the tip stops just short of it.
    static let ringGap: CGFloat = 10
    static let tailHeight: CGFloat = 10
    static let tailHalfWidth: CGFloat = 11
    static let cornerRadius: CGFloat = 18
    /// How far up a card with no target sits, clear of the tab bar.
    static let restingLift: CGFloat = 120

    let origin: CGPoint
    let width: CGFloat
    let tail: Tail?

    static func width(in size: CGSize) -> CGFloat { min(maxWidth, size.width - 2 * margin) }

    /// The tallest a card may be. Longer text scrolls inside the card.
    static func maxHeight(in size: CGSize) -> CGFloat { max(size.height - 2 * edgeMargin, 0) }

    init(anchor: CGRect?, cardHeight: CGFloat, in size: CGSize) {
        width = Self.width(in: size)
        let height = min(cardHeight, Self.maxHeight(in: size))
        let lowest = size.height - Self.edgeMargin - height
        guard let anchor else {
            origin = CGPoint(x: (size.width - width) / 2,
                             y: max(min(size.height - Self.restingLift - height, lowest), Self.edgeMargin))
            tail = nil
            return
        }
        let middle = min(max(anchor.midX, width / 2 + Self.margin), size.width - width / 2 - Self.margin)
        let x = middle - width / 2
        let inset = Self.cornerRadius + Self.tailHalfWidth
        let tipX = min(max(anchor.midX - x, inset), width - inset)
        let gap = Self.ringGap + Self.tailHeight
        let below = anchor.maxY + gap
        let above = anchor.minY - gap - height
        let fitsBelow = below >= Self.edgeMargin && below <= lowest
        let fitsAbove = above >= Self.edgeMargin && above <= lowest
        if fitsBelow, anchor.midY < size.height / 2 || !fitsAbove {
            origin = CGPoint(x: x, y: below)
            tail = Tail(edge: .top, x: tipX)
        } else if fitsAbove {
            origin = CGPoint(x: x, y: above)
            tail = Tail(edge: .bottom, x: tipX)
        } else {
            // Neither side has room: at the end with more of it.
            let roomBelow = size.height - anchor.maxY, roomAbove = anchor.minY
            origin = CGPoint(x: x, y: roomBelow >= roomAbove ? max(lowest, Self.edgeMargin) : Self.edgeMargin)
            tail = nil
        }
    }
}
