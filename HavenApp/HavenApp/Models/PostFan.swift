import CoreGraphics
import Foundation

// MARK: - Post Fan

/// Hold the Post button, or slide up from it, and the post types fan out
/// around it on a quarter circle; slide onto one and let go to open that
/// composer. A plain tap still opens the composer the feed already picks.
///
/// Only the types the app has a composer for today. Photos and videos ride
/// a Note, and there is no composer for going live, so neither is here.
/// diVine keeps its composer (the Reels feed's Post opens it) but is not
/// on the fan. Song and Episode (Logen 2026-12-06) open the Audio sheet
/// on that type, not a composer, and sit last.
/// The numbers and the order live here so Android and web can match them.
enum PostFanKind: String, CaseIterable, Identifiable {
    // Raw values match `ModeComposer`'s, so every kind but `note` and the
    // audio ones maps straight onto the composer that already exists for it.
    case note, poll, article, listing, recipe, song, episode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .note: return "Note"
        case .poll: return "Poll"
        case .article: return "Article"
        case .listing: return "Sell"
        case .recipe: return "Recipe"
        case .song: return "Song"
        case .episode: return "Episode"
        }
    }

    var symbol: String {
        switch self {
        case .note: return "square.and.pencil"
        case .poll: return "chart.bar.xaxis"
        case .article: return "doc.richtext"
        case .listing: return "tag"
        case .recipe: return "fork.knife"
        case .song: return "music.note"
        case .episode: return "mic"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .note: return "Write a note"
        case .poll: return "Post a poll"
        case .article: return "Write an article"
        case .listing: return "Sell something"
        case .recipe: return "Post a recipe"
        case .song: return "Publish a song"
        case .episode: return "Publish an episode"
        }
    }

    /// The Audio sheet type this kind opens, or nil for a composer.
    var audioKind: AudioPublishKind? {
        switch self {
        case .song: return .song
        case .episode: return .episode
        default: return nil
        }
    }
}

enum PostFanLayout {
    /// Distance from the button's middle to each type's middle, in points.
    /// 208 keeps seven circles (15° apart) from touching.
    static let radius: CGFloat = 208
    /// Each type's circle.
    static let itemSide: CGFloat = 48
    /// The label's box, for keeping it clear of its circle.
    static let labelSize = CGSize(width: 60, height: 14)
    /// Room between a circle and its label.
    static let labelGap: CGFloat = 4

    /// Angle of the `index`th of `count` kinds, in degrees, measured the
    /// usual way (0 = right, 90 = up). The first kind sits straight up, the
    /// way a slide up from the button goes first, so Note is the shortest
    /// move; the rest walk a quarter turn toward the middle of the screen.
    static func angle(index: Int, count: Int, opensLeft: Bool) -> CGFloat {
        let step = count > 1 ? 90 / CGFloat(count - 1) : 0
        let sweep = CGFloat(index) * step
        return opensLeft ? 90 + sweep : 90 - sweep
    }

    /// The `index`th kind's middle, as an offset from the button's middle
    /// (screen coordinates: y grows down).
    static func offset(index: Int, count: Int, opensLeft: Bool, radius: CGFloat = radius) -> CGVector {
        let a = angle(index: index, count: count, opensLeft: opensLeft) * .pi / 180
        return CGVector(dx: radius * cos(a), dy: -radius * sin(a))
    }

    /// Where the `index`th kind's label sits, as an offset from the button's
    /// middle: further out along the same line, far enough that its box
    /// clears the circle whatever the angle.
    static func labelOffset(index: Int, count: Int, opensLeft: Bool) -> CGVector {
        let a = angle(index: index, count: count, opensLeft: opensLeft) * .pi / 180
        let reach = abs(cos(a)) * labelSize.width / 2 + abs(sin(a)) * labelSize.height / 2
        return offset(index: index, count: count, opensLeft: opensLeft,
                      radius: radius + itemSide / 2 + labelGap + reach)
    }

    /// Past this far from where the finger went down, in points, the
    /// slide's direction picks (Logen 2026-12-08): the finger need not
    /// reach a circle, so a quick flick picks. Inside it nothing is lit.
    static let deadZone: CGFloat = 28
    /// Degrees a slide may lean past the fan's straight-up end and still
    /// pick its first kind.
    static let upOvershoot: CGFloat = 30
    /// Degrees below level a slide may dip at the fan's far end and still
    /// pick its last kind. Any lower is sliding back down: nothing.
    static let belowLevel: CGFloat = 12

    /// The kind a slide of `slide` (screen coordinates, from where the
    /// finger went down) points at: the one whose angle is nearest the
    /// slide's. Nil inside the dead zone or pointing down, away from the fan.
    static func index(toward slide: CGVector, count: Int, opensLeft: Bool) -> Int? {
        guard count > 0, hypot(slide.dx, slide.dy) >= deadZone else { return nil }
        var a = atan2(-slide.dy, slide.dx) * 180 / .pi
        if opensLeft, a < -90 { a += 360 }
        let low = opensLeft ? 90 - upOvershoot : -belowLevel
        let high = opensLeft ? 180 + belowLevel : 90 + upOvershoot
        guard a >= low, a <= high else { return nil }
        guard count > 1 else { return 0 }
        let step = 90 / CGFloat(count - 1)
        let sweep = opensLeft ? a - 90 : 90 - a
        return min(count - 1, max(0, Int((sweep / step).rounded())))
    }

    // MARK: Motion (shared with Android and web)

    /// The dim's fade in and out, seconds, ease in-out.
    static let dimFade: Double = 0.22
    /// Gap between one kind blooming out and the next, seconds.
    static let openStagger: Double = 0.03
    /// Gap between one kind folding back and the next, seconds.
    static let closeStagger: Double = 0.02
    /// How small a kind starts (and folds back to), of its full size.
    static let bloomFrom: CGFloat = 0.3
    /// How far the lit kind lifts, in points (up the screen).
    static let hoverLift: CGFloat = 6

    /// When the `index`th kind starts blooming out, seconds after open:
    /// first (Note) first.
    static func openDelay(index: Int) -> Double { Double(index) * openStagger }

    /// When the `index`th of `count` kinds starts folding back, seconds
    /// after close: the reverse of opening, last kind first.
    static func closeDelay(index: Int, count: Int) -> Double {
        Double(max(0, count - 1 - index)) * closeStagger
    }

    /// The fan opens toward the wider side of the screen, so it never runs
    /// off the edge: left from a button on the right half.
    static func opensLeft(buttonMidX: CGFloat, screenMidX: CGFloat) -> Bool {
        buttonMidX >= screenMidX
    }
}
