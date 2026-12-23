import CoreGraphics

/// What the reader is looking at on the thread page, and how far down the
/// screen its top is. Whatever loads in around it, that stays there.
struct ReadingAnchor: Equatable {
    struct Row: Equatable {
        let id: String
        /// Measured from the scroll view's top edge.
        let top: CGFloat
        let height: CGFloat
    }

    let id: String
    let top: CGFloat

    /// The note the page is about while its top, or half the screen of it, is
    /// in view: it is what the reader opened or tapped. Otherwise the first
    /// row that starts in the upper half of the screen, and inside a post
    /// taller than that, the post itself.
    static func pick(note: Row?, rows: [Row], viewportHeight: CGFloat) -> ReadingAnchor? {
        guard viewportHeight > 0 else { return nil }
        let half = viewportHeight / 2
        func starts(_ row: Row) -> Bool { row.top >= -0.5 && row.top < viewportHeight - 44 }
        func fills(_ row: Row) -> Bool { row.top < 0 && row.top + row.height >= half }
        if let note, starts(note) || fills(note) { return ReadingAnchor(id: note.id, top: note.top) }
        let first = rows.filter { starts($0) && $0.top < half }.min { $0.top < $1.top }
        let around = rows.filter { $0.top < 0 && $0.top + $0.height > 0 }.max { $0.top < $1.top }
        return (first ?? around).map { ReadingAnchor(id: $0.id, top: $0.top) }
    }
}
