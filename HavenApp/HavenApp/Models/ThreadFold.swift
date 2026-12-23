import CoreGraphics

/// One fold of a thread card on its way, open or closed: where its end is laid
/// out, where it is drawn, and where on screen it is held (`ThreadFoldHold`).
struct ThreadFold {
    let rootId: String
    /// 0 is open, 1 is folded, in between it is on its way.
    var folded: CGFloat
    private var isOpen: Bool
    /// The card's end in the list's content, open and folded.
    private var openEnd: CGFloat
    private var foldedEnd: CGFloat
    /// Where on screen the end stays. Nil for Show, which unfolds downwards
    /// from its button and holds nothing.
    private(set) var heldY: CGFloat?

    /// `end`: the card's end before it changes.
    init(rootId: String, isOpen: Bool, end: CGFloat, contentTop: CGFloat) {
        self.rootId = rootId
        self.isOpen = isOpen
        folded = isOpen ? 1 : 0
        openEnd = end
        foldedEnd = end
        heldY = isOpen ? nil : contentTop + end
    }

    /// Tapped again on the way. What is held stays held; a Show taken back
    /// holds the end from where it is drawn now.
    mutating func turn(isOpen: Bool, contentTop: CGFloat) {
        if !isOpen, heldY == nil { heldY = contentTop + drawnEnd }
        self.isOpen = isOpen
    }

    mutating func laidOut(end: CGFloat) {
        if isOpen { openEnd = end } else { foldedEnd = end }
    }

    private var drawnEnd: CGFloat { openEnd + (foldedEnd - openEnd) * folded }

    /// Where on screen the end has to be laid out to be drawn at `heldY`.
    var markY: CGFloat? {
        heldY.map { $0 + (isOpen ? openEnd : foldedEnd) - drawnEnd }
    }
}
