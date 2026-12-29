import CoreGraphics
import Foundation

/// Where everything on the river sits. The world is 874 high and as wide as
/// the screen's shape makes it, so an iPad or a Mac fills its width. Each
/// relay's and person's spot comes from its key, like a star on the globe.
/// Pure, so `MediaLogicTests` checks it.
struct RiverLayout {
    /// One thin line of a relay's stream, always in the direction notes go.
    struct Strand {
        let points: [CGPoint]
        /// Distance along the line at each point.
        let at: [CGFloat]
        /// Which source or outlet it belongs to.
        let relay: Int
        /// People on it, as distances along it.
        var people: [CGFloat] = []
        /// Its own beat, so neighbours don't sway as one.
        let phase: CGFloat
        /// How freely each point sways, 0 to 1: still where the line is tied.
        let loose: [CGFloat]

        var length: CGFloat { at.last ?? 0 }

        /// `tied`: the point, besides both ends, that holds still (an outlet).
        init(_ points: [CGPoint], relay: Int, phase: CGFloat, tied: Int? = nil) {
            self.points = points
            self.relay = relay
            self.phase = phase
            var at: [CGFloat] = [0]
            for i in points.indices.dropFirst() { at.append(at[i - 1] + RiverLayout.distance(points[i], points[i - 1])) }
            self.at = at
            let pins = [0, at.last ?? 0] + (tied.map { [at[$0]] } ?? [])
            loose = at.map { d in min(1, (pins.map { abs(d - $0) }.min() ?? 0) / 70) }
        }

        /// The point `distance` along the line, and how freely it sways.
        func spot(at distance: CGFloat) -> (point: CGPoint, loose: CGFloat) {
            guard points.count > 1 else { return (points.first ?? .zero, 0) }
            var low = 0, high = at.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if at[mid] <= distance { low = mid } else { high = mid }
            }
            let t = min(1, max(0, (distance - at[low]) / max(0.001, at[high] - at[low])))
            return (RiverLayout.mix(points[low], points[high], t), loose[low] + (loose[high] - loose[low]) * t)
        }
    }

    static let height: CGFloat = 874
    static let coreRadius: CGFloat = 20
    static let deviceRadius: CGFloat = 16
    /// Paired devices drawn around this one.
    static let maxDevices = 6
    static let maxGroupsPerSide = 24
    /// People drawn on one relay's streams.
    static let maxPeople = 90

    let width: CGFloat
    private(set) var sources: [CGPoint] = []
    private(set) var outlets: [CGPoint] = []
    /// This device first.
    private(set) var devices: [CGPoint] = []
    private(set) var groups: [(center: CGPoint, radius: CGFloat)] = []
    private(set) var inflow: [Strand] = []
    private(set) var outflow: [Strand] = []

    var core: CGPoint { CGPoint(x: width / 2, y: 437) }

    /// The area the groups on one side fill: what a zoom into it shows.
    func side(left: Bool) -> CGRect {
        let inner: CGFloat = 94, outer = min(width / 2 - 10, 620)
        let x = left ? core.x - outer : core.x + inner
        return CGRect(x: x, y: 348, width: outer - inner, height: 180)
    }

    static func worldWidth(for size: CGSize) -> CGFloat {
        guard size.height > 0 else { return 402 }
        return min(1700, max(402, height * size.width / size.height))
    }

    /// `seats`: where relays already are, by id. They stay there while more
    /// lists come in and the order changes.
    init(_ map: RiverMap, width: CGFloat, seats: [String: CGPoint] = [:]) {
        self.width = width
        placeDevices(map.devices.count)
        placeGroups(map.groups.count)
        placeSources(map.sources, seats)
        placeOutlets(map.outlets.count)
        runIn(map.sources)
        runOut(map.outlets)
    }

    // MARK: The middle

    /// None until the first read is in: one spot for each device, never more.
    private mutating func placeDevices(_ count: Int) {
        guard count > 0 else { return }
        let around = [CGPoint(x: -58, y: -50), CGPoint(x: 58, y: 50), CGPoint(x: 58, y: -50), CGPoint(x: -58, y: 50),
                      CGPoint(x: -72, y: 0), CGPoint(x: 72, y: 0)]
        devices = [core] + around.prefix(count - 1).map { CGPoint(x: core.x + $0.x, y: core.y + $0.y) }
    }

    /// Groups alternate left and right, so both sides always fill evenly.
    private mutating func placeGroups(_ count: Int) {
        let shown = min(count, Self.maxGroupsPerSide * 2)
        // Both sides use the fuller one's grid, so every circle is one size.
        let most = (shown + 1) / 2
        let left = Self.cells(most, of: most, in: side(left: true), towardRight: true)
        let right = Self.cells(shown / 2, of: most, in: side(left: false), towardRight: false)
        groups = (0..<shown).map { $0 % 2 == 0 ? left[$0 / 2] : right[$0 / 2] }
    }

    /// `count` circles in the roomiest grid that would fit `most` of them in
    /// `area`, against the edge nearest the devices.
    static func cells(_ count: Int, of most: Int, in area: CGRect, towardRight: Bool) -> [(center: CGPoint, radius: CGFloat)] {
        guard count > 0 else { return [] }
        var best = (columns: 1, cell: CGFloat(0))
        for columns in 1...most {
            let rows = (most + columns - 1) / columns
            let cell = min(area.width / CGFloat(columns), area.height / CGFloat(rows), 96)
            if cell > best.cell + 0.01 { best = (columns, cell) }
        }
        let rows = (most + best.columns - 1) / best.columns
        // A row is a circle and the name under it.
        let high = min(area.height / CGFloat(rows), 104)
        return (0..<count).map { i in
            let column = i / rows, row = i % rows
            let inColumn = min(rows, count - column * rows)
            let x = (CGFloat(column) + 0.5) * best.cell
            return (CGPoint(x: towardRight ? area.maxX - x : area.minX + x,
                            y: area.midY + (CGFloat(row) - CGFloat(inColumn - 1) / 2) * high), best.cell * 0.27)
        }
    }

    // MARK: The top

    /// The river's own bend, left and right down the middle.
    func bend(_ y: CGFloat) -> CGFloat {
        core.x + 24 * sin((y - 345) / 78) * Self.smooth(0, 90, abs(y - 345))
    }

    private mutating func placeSources(_ list: [RiverMap.Source], _ seats: [String: CGPoint]) {
        var taken = list.compactMap { seats[$0.id] }
        for (i, source) in list.enumerated() {
            var random = Seeded(source.id)
            // The relays worth a name keep clear of the edges and the top bar.
            let named = i < 10
            if let seat = seats[source.id] { sources.append(seat); continue }
            let xs = named ? 58...(width - 58) : -24...(width + 24)
            let ys: ClosedRange<CGFloat> = named ? 132...300 : -60...306
            var best = CGPoint(x: width / 2, y: 0), far: CGFloat = -1
            for _ in 0..<14 {
                let p = CGPoint(x: random.next(in: xs), y: random.next(in: ys))
                if p.y > 70, abs(p.x - bend(p.y)) < (named ? 52 : 26) + max(0, p.y - 120) * 0.12 { continue }
                let clear = taken.map { Self.distance($0, p) }.min() ?? 1000
                if clear > far { far = clear; best = p }
            }
            sources.append(best)
            taken.append(best)
        }
    }

    private mutating func runIn(_ list: [RiverMap.Source]) {
        for side in [CGFloat(-1), 1] {
            // Whoever joins later joins on the outside, so no two cross.
            let joins = list.indices.filter { list[$0].flows && (sources[$0].x < bend(max(60, sources[$0].y))) == (side < 0) }
                .map { i in (relay: i, y: min(338, max(120, sources[i].y + 46 + abs(sources[i].x - core.x) * 0.2))) }
                .sorted { $0.y != $1.y ? $0.y < $1.y : $0.relay < $1.relay }
            let counts = joins.map { min(6, 2 + list[$0.relay].people.count / 14) }
            // The trunk stays between the devices beside it, however many run.
            let step = min(0.62, 27 / CGFloat(max(1, counts.reduce(0, +))))
            var lane: CGFloat = 0.3
            for (join, count) in zip(joins, counts) {
                var random = Seeded(list[join.relay].id + "in")
                var strands: [Strand] = []
                for _ in 0..<count {
                    lane += step
                    let off = lane * side
                    var p = Self.curve(sources[join.relay], CGPoint(x: bend(join.y) + off, y: join.y))
                    var y = join.y + 8
                    while y < 345 { p.append(CGPoint(x: bend(y) + off, y: y)); y += 8 }
                    if lane < 13 {
                        // The middle of the river runs straight down into you.
                        p += Self.curve(p[p.count - 1], CGPoint(x: core.x + off * 0.8, y: core.y - 14), 14).dropFirst()
                    } else {
                        // The rest pass the devices above and come in beside you.
                        let out = core.x + side * (22 + lane * 0.62)
                        p += Self.curve(p[p.count - 1], CGPoint(x: out, y: core.y - 26), 22).dropFirst()
                        p += Self.curve(p[p.count - 1], CGPoint(x: core.x + side * 14, y: core.y + random.next(in: -4...12)), 18).dropFirst()
                    }
                    strands.append(Strand(p, relay: join.relay, phase: random.next(in: 0...6.28)))
                }
                Self.seat(list[join.relay].people, on: &strands)
                inflow += strands
            }
        }
    }

    // MARK: The bottom

    private mutating func placeOutlets(_ count: Int) {
        guard count > 0 else { return }
        let columns = max(1, min(count, Int((width - 40) / 112)))
        let rows = (count + columns - 1) / columns
        let top: CGFloat = rows == 1 ? 650 : 606, gap = rows == 1 ? 0 : min(52, 104 / CGFloat(rows - 1))
        for i in 0..<count {
            let row = i / columns, column = i % columns
            let inRow = min(columns, count - row * columns)
            let spread = min(width - 120, CGFloat(inRow - 1) * 220)
            let t = inRow == 1 ? 0 : CGFloat(column) / CGFloat(inRow - 1) - 0.5
            // Neighbours sit a little higher and lower, so names have room.
            let dip: CGFloat = rows == 1 ? (column % 2 == 0 ? 0 : 34) : (column % 2 == 0 ? 0 : 12)
            let nudge: CGFloat = inRow == 1 && row > 0 ? 40 : 0
            outlets.append(CGPoint(x: core.x + t * spread + nudge, y: top + CGFloat(row) * gap + dip))
        }
    }

    private mutating func runOut(_ list: [RiverMap.Outlet]) {
        for (i, outlet) in list.enumerated() {
            var random = Seeded(outlet.id + "out")
            let end = outlets[i], lane = (CGFloat(i) - CGFloat(list.count - 1) / 2) * min(9, 34 / CGFloat(max(1, list.count)))
            var strands: [Strand] = [], starts: [CGFloat] = []
            for k in 0..<7 {
                let l = (CGFloat(k) - 3) / 3
                let meet = CGPoint(x: core.x + lane + l * 3.5, y: 556)
                var p: [CGPoint]
                if abs(l) < 0.4 {
                    p = Self.curve(CGPoint(x: core.x + l * 12, y: core.y + 12), meet, 16)
                } else {
                    // Around the outside of the devices below, and back in.
                    let side: CGFloat = l < 0 ? -1 : 1, x = core.x + side * (84 + abs(l) * 5 + lane * 0.12)
                    p = Self.curve(CGPoint(x: core.x + side * 14, y: core.y + 6), CGPoint(x: x, y: 478), 20)
                    p += Self.curve(p[p.count - 1], CGPoint(x: x, y: 498), 8).dropFirst()
                    p += Self.curve(p[p.count - 1], meet, 26).dropFirst()
                }
                p += Self.curve(p[p.count - 1], CGPoint(x: end.x + l * 3, y: end.y), 28).dropFirst()
                let start = p.count - 1
                p += Self.curve(p[p.count - 1], CGPoint(x: end.x + l * 44 + (end.x - core.x) * 0.2, y: 930), 14).dropFirst()
                strands.append(Strand(p, relay: i, phase: random.next(in: 0...6.28), tied: start))
                starts.append(strands[k].at[start])
            }
            // Your readers are past the relay, where your posts go on to.
            Self.seat(outlet.people, on: &strands, from: starts)
            outflow += strands
        }
    }

    /// Each person's dot, spread over a relay's lines by their key.
    private static func seat(_ people: [String], on strands: inout [Strand], from starts: [CGFloat]? = nil) {
        guard !strands.isEmpty else { return }
        for person in people.prefix(maxPeople) {
            var random = Seeded(person)
            let k = min(strands.count - 1, Int(random.next(in: 0...1) * CGFloat(strands.count)))
            strands[k].people.append(random.next(in: (starts?[k] ?? 0)...strands[k].length))
        }
    }

    // MARK: Geometry

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
    static func smooth(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    /// Leaves `a` and reaches `b` heading straight down.
    static func curve(_ a: CGPoint, _ b: CGPoint, _ steps: Int = 22) -> [CGPoint] {
        let h = (b.y - a.y) * 0.55
        let c = CGPoint(x: a.x, y: a.y + h), d = CGPoint(x: b.x, y: b.y - h)
        return (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            let p = mix(a, c, t), q = mix(c, d, t), r = mix(d, b, t)
            return mix(mix(p, q, t), mix(q, r, t), t)
        }
    }

    /// The same numbers for the same key on every launch and device
    /// (Swift's own hash changes each run).
    struct Seeded {
        private var state: UInt64

        init(_ key: String) {
            state = key.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        }

        mutating func next(in range: ClosedRange<CGFloat>) -> CGFloat {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return range.lowerBound + (range.upperBound - range.lowerBound) * CGFloat(z >> 40) / CGFloat(1 << 24)
        }
    }
}
