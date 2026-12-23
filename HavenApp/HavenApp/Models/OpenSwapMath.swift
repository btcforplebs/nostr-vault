import CoreGraphics

/// The numbers behind a line opening into its post and closing again.
enum OpenSwapMath {
    /// A picture fades where it is laid out; it never travels. `arrival` goes
    /// from 0 to 1 while it comes in. That fade is over in the first quarter
    /// of the move, before the card has grown far enough to show its place
    /// empty. `departure` goes from 1 to 0 while it leaves: it stays until the
    /// closing card has covered most of it.
    static func pictureOpacity(arrival: Double, departure: Double = 1) -> Double {
        min(clamp(arrival * 4), clamp(departure * 4))
    }

    /// How much is left of a post, by its spring's `value`. One that leaves
    /// says so on its first frame, when `value` is still 1. One tapped again
    /// on its way out is back at once, not when the spring ends: until then
    /// its top was cut off.
    static func departure(_ value: Double, isLeaving: Bool) -> Double { isLeaving ? min(value, 0.999) : 1 }

    /// What gives way is gone in the first quarter; what takes its place
    /// shows from there on.
    static func goingOpacity(departure: Double) -> Double { clamp(1 - (1 - departure) * 4) }
    static func comingOpacity(arrival: Double) -> Double { clamp((arrival - 0.25) / 0.5) }

    /// How far above or below its final place the tapped note is still drawn.
    static func rise(from start: CGFloat, to end: CGFloat, progress: Double) -> CGFloat {
        (start - end) * CGFloat(1 - clamp(progress))
    }

    /// A card's height on the way from the row that was tapped to its own.
    static func height(from start: CGFloat, to end: CGFloat, progress: Double) -> CGFloat {
        guard start > 0, start < end else { return end }
        return start + (end - start) * CGFloat(clamp(progress))
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
