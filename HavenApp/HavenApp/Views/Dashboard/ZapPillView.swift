import SwiftUI

extension Color {
    /// "Sats you zapped": told apart from `havenZapGold` for colour blindness.
    static let havenZapOut = Color(red: 0.851, green: 0.282, blue: 0.059)
}

/// The lightning pill: gold from the left for sats zapped to you, orange from
/// the right for sats you zapped, and a bolt where the two meet. Always full
/// when there was a zap. A picture only: the numbers under it say the amounts,
/// so it is hidden from VoiceOver.
struct ZapPillView: View, Animatable {
    /// Nil: couldn't check, or still loading.
    var received: Int?
    var sent: Int?
    /// True while a side is still loading: drawn empty, not striped.
    var isLoading = false
    /// 0: sides empty, bolt in the middle. 1: in place.
    var progress: CGFloat = 1

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    static let pillHeight: CGFloat = 54
    static let height: CGFloat = pillHeight + 24
    private static let rim: CGFloat = 5
    private static let bolt: [CGPoint] = [CGPoint(x: 9, y: -36), CGPoint(x: -15, y: 5), CGPoint(x: -2, y: 5),
                                          CGPoint(x: -9, y: 36), CGPoint(x: 15, y: -5), CGPoint(x: 2, y: -5)]

    private var missing: Bool { !isLoading && (received == nil || sent == nil) }
    private var none: Bool { isLoading || ((received ?? 0) == 0 && (sent ?? 0) == 0 && !missing) }

    /// Where the bolt rests, for the tap areas over the picture.
    static func boltX(received: Int?, sent: Int?, width: CGFloat) -> CGFloat {
        ZapPillMath.boltX(received: received, sent: sent, left: rim, right: width - rim)
    }

    var body: some View {
        Canvas { context, size in
            let top = (size.height - Self.pillHeight) / 2
            let left = Self.rim, right = size.width - Self.rim, mid = size.width / 2
            let outer = CGRect(x: 0, y: top, width: size.width, height: Self.pillHeight)
            let inner = outer.insetBy(dx: Self.rim, dy: Self.rim)
            let rest = isLoading ? mid : Self.boltX(received: received, sent: sent, width: size.width)
            let x = mid + (rest - mid) * progress

            // The rim is the vault arch's stone.
            context.opacity = none ? 0.6 : 1
            context.fill(Capsule().path(in: outer), with: .linearGradient(
                Gradient(stops: [.init(color: Color(red: 0.659, green: 0.510, blue: 0.353), location: 0),
                                 .init(color: Color(red: 0.353, green: 0.267, blue: 0.192), location: 0.6),
                                 .init(color: Color(red: 0.227, green: 0.165, blue: 0.114), location: 1)]),
                startPoint: outer.origin, endPoint: CGPoint(x: outer.minX + outer.width * 0.25, y: outer.maxY)))
            context.opacity = 1
            context.fill(Capsule().path(in: inner), with: .color(Color(red: 0.051, green: 0.031, blue: 0.016)))

            var fills = context
            fills.clip(to: Capsule().path(in: inner))
            if missing { fills.opacity = 0.55 }
            // The colours meet along the bolt's own slant.
            func side(from end: CGFloat, to edge: CGFloat) -> Path {
                var path = Path()
                path.addLines([CGPoint(x: end, y: top), CGPoint(x: edge + 7.5, y: top),
                               CGPoint(x: edge - 7.5, y: top + Self.pillHeight), CGPoint(x: end, y: top + Self.pillHeight)])
                path.closeSubpath()
                return path
            }
            func vertical(_ a: Color, _ b: Color, _ c: Color) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [a, b, c]), startPoint: CGPoint(x: 0, y: top),
                                endPoint: CGPoint(x: 0, y: top + Self.pillHeight))
            }
            let gold = vertical(Color(red: 0.973, green: 0.714, blue: 0.345), .havenZapGold, Color(red: 0.867, green: 0.553, blue: 0.145))
            let orange = vertical(Color(red: 0.910, green: 0.357, blue: 0.133), .havenZapOut, Color(red: 0.741, green: 0.235, blue: 0.039))
            let farLeft = left - 10, farRight = right + 10
            if !isLoading {
                if let received, received > 0 {
                    // Only this side: all one colour.
                    let edge = (sent ?? 0) == 0 && sent != nil ? farRight + 10 : (sent == nil ? mid : rest)
                    fills.fill(side(from: farLeft, to: farLeft + (edge - farLeft) * progress), with: gold)
                }
                if let sent, sent > 0 {
                    let edge = (received ?? 0) == 0 && received != nil ? farLeft - 10 : (received == nil ? mid : rest)
                    fills.fill(side(from: farRight, to: farRight - (farRight - edge) * progress), with: orange)
                }
                if received == nil { Self.stripes(&fills, in: side(from: farLeft, to: mid), bounds: inner) }
                if sent == nil { Self.stripes(&fills, in: side(from: farRight, to: mid), bounds: inner) }
            }

            // A dark edge, so the two colours never touch.
            var bolt = Path()
            bolt.addLines(Self.bolt.map { CGPoint(x: x + $0.x, y: size.height / 2 + $0.y) })
            bolt.closeSubpath()
            context.stroke(bolt, with: .color(Color(red: 0.11, green: 0.11, blue: 0.118)),
                           style: StrokeStyle(lineWidth: 5, lineJoin: .round))
            context.fill(bolt, with: .color(none || missing ? Color(red: 0.553, green: 0.478, blue: 0.4)
                                                            : Color(red: 1, green: 0.945, blue: 0.839)))
        }
        .frame(height: Self.height)
        .accessibilityHidden(true)
    }

    /// The side that couldn't be checked.
    private static func stripes(_ context: inout GraphicsContext, in path: Path, bounds: CGRect) {
        var striped = context
        striped.clip(to: path)
        striped.fill(Path(bounds), with: .color(Color(red: 0.086, green: 0.063, blue: 0.043)))
        var lines = Path()
        var x = bounds.minX - bounds.height
        while x < bounds.maxX + bounds.height {
            lines.move(to: CGPoint(x: x, y: bounds.maxY))
            lines.addLine(to: CGPoint(x: x + bounds.height * 0.7, y: bounds.minY))
            x += 9
        }
        striped.stroke(lines, with: .color(Color(red: 0.42, green: 0.345, blue: 0.275)), lineWidth: 2.5)
    }
}
