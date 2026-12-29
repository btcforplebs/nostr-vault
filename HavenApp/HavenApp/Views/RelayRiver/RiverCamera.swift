import CoreGraphics
import Foundation

/// Looks at the river: pan, pinch and fly, in the world's own points.
/// Pure, so `MediaLogicTests` checks it.
struct RiverCamera {
    static let zoomRange: ClosedRange<CGFloat> = 0.85...8

    var center = CGPoint(x: 201, y: 437)
    var zoom: CGFloat = 1
    private(set) var goal: (center: CGPoint, zoom: CGFloat)?
    var flying: Bool { goal != nil }
    /// Where it is, or is on its way to.
    var heading: (center: CGPoint, zoom: CGFloat) { goal ?? (center, zoom) }

    /// Screen points per world point.
    func scale(in size: CGSize) -> CGFloat { zoom * size.height / RiverLayout.height }

    func screen(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let s = scale(in: size)
        return CGPoint(x: (p.x - center.x) * s + size.width / 2, y: (p.y - center.y) * s + size.height / 2)
    }

    func world(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let s = scale(in: size)
        return CGPoint(x: (p.x - size.width / 2) / s + center.x, y: (p.y - size.height / 2) / s + center.y)
    }

    /// Never off the river, whatever the fingers do.
    mutating func clamp(width: CGFloat) {
        zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom))
        center.x = min(width, max(0, center.x))
        center.y = min(RiverLayout.height, max(0, center.y))
    }

    mutating func stop() { goal = nil }

    mutating func fly(to center: CGPoint, zoom: CGFloat, animated: Bool = true) {
        let zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom))
        guard animated else {
            self.center = center
            self.zoom = zoom
            goal = nil
            return
        }
        goal = (center, zoom)
    }

    /// The world point under the fingers stays under them.
    mutating func pinch(to zoom: CGFloat, holding point: CGPoint, at screen: CGPoint, in size: CGSize, width: CGFloat) {
        goal = nil
        self.zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom))
        let s = scale(in: size)
        center = CGPoint(x: point.x - (screen.x - size.width / 2) / s, y: point.y - (screen.y - size.height / 2) / s)
        clamp(width: width)
    }

    mutating func step(dt: TimeInterval) {
        guard let goal else { return }
        let k = 1 - exp(-CGFloat(min(0.05, max(0, dt))) * 5.5)
        zoom = exp(log(zoom) + (log(goal.zoom) - log(zoom)) * k)
        center = RiverLayout.mix(center, goal.center, k)
        if abs(zoom / goal.zoom - 1) < 0.002, RiverLayout.distance(center, goal.center) * zoom < 0.3 {
            (center, zoom) = goal
            self.goal = nil
        }
    }

    /// Zoom that shows all of `area` between the top bar and the dock.
    static func fit(_ area: CGRect, in size: CGSize) -> CGFloat {
        guard size.height > 0 else { return 1 }
        let base = size.height / RiverLayout.height
        return min(size.width * 0.94 / (area.width * base), size.height * 0.62 / (area.height * base))
    }
}
