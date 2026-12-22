import CoreGraphics

/// The numbers behind `OpenMorph`: where each half of the swap is drawn, how
/// big and how visible, with `progress` 1 at rest and 0 when gone.
enum OpenMorphMath {
    /// The text halves trade places in the first third of an open and the
    /// last third of a close. They add up to one, so the text is never blank
    /// and never doubled for long. The line's own progress runs the other way.
    static func postOpacity(progress: Double) -> Double { clamp(progress * 3) }
    static func lineOpacity(progress: Double, fade: Double = 3) -> Double { clamp(1 - (1 - progress) * fade) }

    /// The post's text, drawn at the line's text size at the start.
    static func textScale(line: CGFloat, post: CGFloat, progress: Double) -> CGFloat {
        guard line > 0, post > 0 else { return 1 }
        return grow(from: line / post, progress)
    }

    /// The post's picture, fitted in the line's small one at the start, and
    /// never bigger than it ends.
    static func pictureScale(from start: CGSize, to end: CGSize, progress: Double) -> CGFloat {
        guard start.width > 0, start.height > 0, end.width > 0, end.height > 0 else { return 1 }
        return grow(from: min(1, start.width / end.width, start.height / end.height), progress)
    }

    /// How far off its final place something is still drawn.
    static func offset(from start: CGPoint, to end: CGPoint, progress: Double) -> CGSize {
        let left = CGFloat(1 - clamp(progress))
        return CGSize(width: (start.x - end.x) * left, height: (start.y - end.y) * left)
    }

    /// A card's height on the way from the row that was tapped to its own.
    static func height(from start: CGFloat, to end: CGFloat, progress: Double) -> CGFloat {
        guard start > 0, start < end else { return end }
        return start + (end - start) * CGFloat(clamp(progress))
    }

    private static func grow(from start: CGFloat, _ progress: Double) -> CGFloat {
        start + (1 - start) * CGFloat(clamp(progress))
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
