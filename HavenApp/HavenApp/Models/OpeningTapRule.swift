import Foundation

/// The second tap on a feed post, while the first one's spring still opens it.
/// The list is moving then, and a tap on a moving list is normally only the
/// touch that stops it. This one counts, but only on the spring that is
/// opening that post (not on a jump to the top or any other scroll of ours),
/// and only as a tap: a press that rests on the post just stops it.
enum OpeningTapRule {
    static let longestPress: TimeInterval = 0.3

    /// At touch-down. `tapMoveLeft` is `MotionStage.feed.remaining`.
    static func allows(scrollIsOurs: Bool, tapMoveLeft: Double) -> Bool {
        scrollIsOurs && tapMoveLeft > 0
    }

    static func opens(allowedAtDown: Bool, press: TimeInterval, travel: CGFloat, maxTravel: CGFloat) -> Bool {
        allowedAtDown && press <= longestPress && travel <= maxTravel
    }
}
