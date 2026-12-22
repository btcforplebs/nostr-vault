import Foundation

/// A feed row shows at most `maxCharacters` of a note's text; the thread
/// page (the focused note) shows all of it. The whole text was formatted on
/// the main thread and laid out with no line limit, so a 100 KB note (or one
/// with thousands of links) stalled every scroll past it (crash review R5).
enum HugeNoteClamp {
    static let maxCharacters = 3_000

    /// `text` cut at the last whitespace before the limit, and whether it was cut.
    static func clamp(_ text: String, limit: Int = maxCharacters) -> (text: String, clamped: Bool) {
        guard text.count > limit else { return (text, false) }
        var cut = String(text.prefix(limit))
        // Never split a word or a URL; a single 3,000-character word is cut as is.
        if let space = cut.lastIndex(where: \.isWhitespace), cut.distance(from: cut.startIndex, to: space) > limit / 2 {
            cut = String(cut[..<space])
        }
        return (cut + "…", true)
    }
}
