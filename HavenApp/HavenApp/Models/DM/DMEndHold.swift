import CoreGraphics

/// Whether the reader is at the end of a chat, and what to do when the chat's
/// box changes height: the keyboard, a taller message box, the reply bar.
///
/// A list keeps its top when it gets shorter, so its end slides under the
/// keyboard. At the end, the chat goes back to its end; reading older
/// messages, nothing moves (Android: `DMKeyboardFollow`).
struct DMEndHold {
    /// Starts true: a chat opens at the bottom.
    private(set) var isAtEnd = true
    private var markerY: CGFloat?
    private var height: CGFloat?
    /// Sent back to the end after a resize; the marker hasn't been seen since.
    private var isReturning = false

    /// The end-of-list marker is at `markerY` in a box `height` tall. While
    /// that height is news, `resized` hasn't asked yet where the reader was
    /// before it, so only the place is kept.
    mutating func moved(markerY: CGFloat, height: CGFloat) {
        self.markerY = markerY
        if self.height == nil { self.height = height }
        guard self.height == height else { return }
        isReturning = false
        isAtEnd = DMThreadFollow.isNearBottom(bottomMarkerY: markerY, visibleHeight: height)
    }

    /// The box is `height` tall now. True when the chat has to go back to its
    /// end: it got shorter and the reader was there.
    mutating func resized(to height: CGFloat) -> Bool {
        guard height > 0, height != self.height else { return false }
        let before = self.height
        self.height = height
        if let before, height < before, isAtEnd {
            isReturning = true
            return true
        }
        if let markerY { isAtEnd = DMThreadFollow.isNearBottom(bottomMarkerY: markerY, visibleHeight: height) }
        return false
    }

    /// The chat is on its way to its end.
    mutating func headsToEnd() { isAtEnd = true }

    /// The reader scrolled up, or jumped to another message.
    mutating func left() { isAtEnd = false }

    /// The end of the list is too far away to be drawn. When the box getting
    /// shorter did that, the reader hasn't gone anywhere.
    mutating func leftEnd(height: CGFloat) {
        guard self.height == height, !isReturning else { return }
        isAtEnd = false
        markerY = nil
    }
}
