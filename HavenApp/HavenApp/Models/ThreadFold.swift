import CoreGraphics

/// One fold of a thread card on its way, open or closed: how tall it is laid
/// out, how tall it is drawn, and where the list's top has to be for the
/// card's end to stay in place on screen (`ThreadFoldHold`).
///
/// Heights only: a folded card can end up laid out above the screen, and a
/// lazy list says nothing reliable about where such a card is.
struct ThreadFold {
    let rootId: String
    /// 0 is open, 1 is folded, in between it is on its way.
    var folded: CGFloat
    private var isOpen: Bool
    private var openHeight: CGFloat
    private var foldedHeight: CGFloat
    /// The list's top plus the card's drawn height: held still, the card's
    /// end is too. Nil for Show, which unfolds downwards from its button and
    /// holds nothing.
    private var held: CGFloat?

    /// `height`: the card's before it changes. `contentTop`: the top of the
    /// list's content on screen.
    init(rootId: String, isOpen: Bool, height: CGFloat, contentTop: CGFloat) {
        self.rootId = rootId
        self.isOpen = isOpen
        folded = isOpen ? 1 : 0
        openHeight = height
        foldedHeight = height
        held = isOpen ? nil : contentTop + height
    }

    /// Tapped again on the way. What is held stays held; a Show taken back
    /// holds the end from where it is drawn now.
    mutating func turn(isOpen: Bool, contentTop: CGFloat) {
        if !isOpen, held == nil { held = contentTop + drawnHeight }
        self.isOpen = isOpen
    }

    mutating func laidOut(height: CGFloat) {
        if isOpen { openHeight = height } else { foldedHeight = height }
    }

    private var drawnHeight: CGFloat { openHeight + (foldedHeight - openHeight) * folded }

    /// Where the top of the list's content goes on this frame.
    var contentTop: CGFloat? { held.map { $0 - drawnHeight } }
}
