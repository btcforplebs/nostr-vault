import CoreGraphics

/// Whether the reader left the end of a chat, or the end left them.
///
/// The end-of-list marker goes off screen both when the reader scrolls up and
/// when something grows below them: five messages at once, a photo that
/// loads. Reading the marker alone stopped the chat following after a quick
/// burst. The messages tell the two apart: scrolling up moves them down the
/// screen, growing below leaves them where they are.
struct ChatEndWatch: Equatable {
    /// How far the messages may move before it is the reader.
    static let nudge: CGFloat = 40

    /// Where each drawn message was when the end was last at rest on screen.
    private var rest: [String: CGFloat] = [:]
    /// The chat is scrolling itself down; the end hasn't come to rest yet.
    private(set) var isHeading = true

    /// The chat scrolls itself to its end.
    mutating func heads() { isHeading = true }

    /// The end is at rest on screen, with these messages above it.
    mutating func settled(_ rows: [String: CGFloat]) {
        rest = rows
        isHeading = false
    }

    /// The reader's finger, or a jump to a message: not on the way down any more.
    mutating func stops() { isHeading = false }

    enum Why: Equatable {
        /// The reader scrolled up.
        case left
        /// They only moved it a little: they are still at the end.
        case nudged
        /// Something grew below: the chat goes back to its end.
        case grew
        /// On its way down.
        case heading
    }

    /// Why the end is off screen.
    func why(_ rows: [String: CGFloat]) -> Why {
        guard !isHeading else { return .heading }
        // The topmost of the ones still drawn: what grew is below its top edge.
        guard let top = rest.filter({ rows[$0.key] != nil }).min(by: { $0.value < $1.value }),
              let now = rows[top.key] else { return .left }
        let moved = now - top.value
        return moved > Self.nudge ? .left : moved > 1 ? .nudged : .grew
    }
}

/// Keeps the message being read where it is on screen when older ones are
/// drawn above it.
enum ChatHoldPlace {
    /// The message to hold: the first with its top edge on screen, else the
    /// one that fills it. `rows` are the drawn ones, in the chat's own space.
    static func anchor(_ rows: [String: CGRect], height: CGFloat, among: Set<String>) -> String? {
        let seen = rows.filter { among.contains($0.key) && $0.value.maxY > 0 && $0.value.minY < height }
        let whole = seen.filter { $0.value.minY >= 0 && $0.value.maxY <= height }
        return (whole.isEmpty ? seen : whole).min { $0.value.minY < $1.value.minY }?.key
    }

    /// The scroll anchor that puts a message `row` tall and wide back at `row.minY`
    /// (`scrollTo` lines up the same fraction of the message and of the chat).
    static func fraction(_ row: CGRect, height: CGFloat) -> CGFloat {
        let room = height - row.height
        return abs(room) < 1 ? 0 : row.minY / room
    }
}
