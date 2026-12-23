import CoreGraphics

/// A tapped line on its way to its place on screen, straight there in one
/// direction. The list is put where the line has to be on this frame, by where
/// the line is laid out on this frame (`ThreadFoldHold`): a scroll animated
/// beside the opening post ran a frame ahead of it, and the posts under it
/// went up before they came down.
struct TapGlide {
    let lineId: String
    /// The line's top on screen, at the tap and at the end.
    let from: CGFloat
    let to: CGFloat
    /// 0 at the tap, 1 at the end.
    var progress: CGFloat = 0
    /// The line's top in the list's content. Moves while a post above closes.
    var lineTop: CGFloat

    /// Where the top of the list's content goes on this frame.
    var contentTop: CGFloat { from + (to - from) * progress - lineTop }
}
