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
        /// The account's messages come in on it, not the notes it reads.
        let messages: Bool
        /// People on it, as distances along it.
        var people: [CGFloat] = []
        /// Its own beat, so neighbours don't sway as one.
        let phase: CGFloat
        /// How freely each point sways, 0 to 1: still where the line is tied.
        let loose: [CGFloat]

        var length: CGFloat { at.last ?? 0 }

        /// `tied`: the point, besides both ends, that holds still (an outlet).
        init(_ points: [CGPoint], relay: Int, messages: Bool = false, phase: CGFloat, tied: Int? = nil) {
            self.points = points
            self.relay = relay
            self.messages = messages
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
    /// The one ten-sided shape in the middle: your vault's relay and its mesh
    /// devices. Center to corner, closed and open.
    static let shapeRadius: CGFloat = 64, openRadius: CGFloat = 90
    /// Half of its flat top and bottom edges, where every stream comes and goes.
    static let edge: CGFloat = 17
    static let coreRadius: CGFloat = 15
    static let deviceRadius: CGFloat = 12
    /// Paired devices drawn around this one.
    static let maxDevices = 6
    static let maxGroupsPerSide = 24
    /// People drawn on one relay's streams.
    static let maxPeople = 90
    static let linesOut = 7
    /// Message lines from each relay the account's messages arrive on.
    static let messageLines = 3

    let width: CGFloat
    private(set) var sources: [CGPoint] = []
    private(set) var outlets: [CGPoint] = []
    /// This device first, as they sit inside the open shape.
    private(set) var devices: [CGPoint] = []
    private(set) var groups: [(center: CGPoint, radius: CGFloat)] = []
    private(set) var inflow: [Strand] = []
    private(set) var outflow: [Strand] = []

    var core: CGPoint { CGPoint(x: width / 2, y: 437) }

    /// The area the group relays on one side fill: what a zoom into it shows.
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
        placeGroups(map.groupRelays.count)
        placeSources(map.sources, seats)
        placeOutlets(map.outlets.count)
        runIn(map.sources)
        runOut(map.outlets)
    }

    // MARK: The middle

    /// None until the first read is in: one spot for each device, never more.
    private mutating func placeDevices(_ count: Int) {
        guard count > 0 else { return }
        let others = min(count - 1, Self.maxDevices)
        // One other: side by side. More: around this one.
        guard others > 1 else {
            devices = [-34, 34].prefix(count).map { CGPoint(x: core.x + (count == 1 ? 0 : $0), y: core.y - 6) }
            return
        }
        let first: CGFloat = others % 2 == 0 && others != 4 ? 0 : (others == 4 ? .pi / 4 : -.pi / 2)
        devices = [CGPoint(x: core.x, y: core.y - 6)] + (0..<others).map { i in
            let turn = first + 2 * .pi * CGFloat(i) / CGFloat(others)
            return CGPoint(x: core.x + cos(turn) * 56, y: core.y - 6 + sin(turn) * 56)
        }
    }

    /// The shape's corners round `center`: ten, with a flat top and bottom.
    static func corners(_ center: CGPoint, _ radius: CGFloat) -> [CGPoint] {
        (0..<10).map { i in
            let turn = (CGFloat(i) + 0.5) * .pi / 5 - .pi / 2
            return CGPoint(x: center.x + cos(turn) * radius, y: center.y + sin(turn) * radius)
        }
    }

    /// Group relays alternate left and right, so both sides always fill evenly.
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

    private mutating func placeSources(_ list: [RiverMap.Source], _ seats: [String: CGPoint]) {
        // Streaming relays come first and take the room they need.
        let flowing = list.prefix { $0.flows }.count
        var taken = list.prefix(flowing).compactMap { seats[$0.id] }
        // Where the names go at first sight. No later dot sits on one.
        var plates: [CGRect] = []
        let page = CGRect(x: 0, y: 122, width: width, height: Self.height - 122)
        func covers(_ p: CGPoint, _ radius: CGFloat) -> Bool {
            plates.contains { Self.touches($0, p, radius) } || sources.prefix(flowing).contains { Self.distance($0, p) < 16 }
        }
        for (i, source) in list.enumerated() {
            if i == flowing { taken += list.dropFirst(flowing).compactMap { seats[$0.id] }.filter { !covers($0, Self.mostRadius) } }
            var random = Seeded(source.id)
            // The relays worth a name keep clear of the edges and the top bar.
            let named = i < 10
            let radius = Self.dotRadius(source)
            func plate(_ p: CGPoint) -> CGRect? {
                Self.namePlate(Self.nameSize(source.name), at: p, radius: radius, dots: taken.map { ($0, Self.mostRadius) }, names: plates, in: page)
            }
            // A faint one steps aside when a stream's name needs its place.
            if let seat = seats[source.id], source.flows || !covers(seat, Self.mostRadius) {
                sources.append(seat)
                if source.flows, let own = plate(seat) { plates.append(own) }
                continue
            }
            let xs = named ? 58...(width - 58) : -24...(width + 24)
            let ys: ClosedRange<CGFloat> = named ? 132...300 : -60...306
            var best = CGPoint(x: width / 2, y: 0), far: CGFloat = -1, own: CGRect?
            for _ in 0..<40 {
                let p = CGPoint(x: random.next(in: xs), y: random.next(in: ys))
                if p.y > 70, abs(p.x - core.x) < (named ? 52 : 26) + max(0, p.y - 120) * 0.12 { continue }
                var clear = taken.map { Self.distance($0, p) }.min() ?? 1000
                // Room for its name comes first, then room from the others.
                let room = source.flows ? plate(p) : nil
                if covers(p, Self.mostRadius) { clear *= 0.001 } else if source.flows, room == nil { clear *= 0.01 }
                if clear > far { far = clear; best = p; own = room }
            }
            sources.append(best)
            taken.append(best)
            if let own { plates.append(own) }
        }
    }

    // MARK: Incoming names

    /// How far a relay's dot reaches at first sight, its ring included.
    static func dotRadius(_ source: RiverMap.Source) -> CGFloat {
        1.5 + min(4.5, sqrt(CGFloat(source.people.count)) * 0.42) + (source.flows ? 3.7 : 0)
    }
    /// The biggest a dot gets, for the ones still filling with people.
    private static let mostRadius: CGFloat = 9.7

    /// Room for a name before it is measured, a little generous.
    static func nameSize(_ name: String) -> CGSize { CGSize(width: CGFloat(min(name.count, 26)) * 6.6, height: 15) }

    /// Where a relay's name goes, its dark plate included: above its dot, then
    /// beside it on the outer side, the inner side, then under it. The first
    /// spot on the page that touches no dot, its own included, and no other
    /// name. Nil when there is none: the name waits for a closer look.
    static func namePlate(_ text: CGSize, at p: CGPoint, radius: CGFloat, dots: [(center: CGPoint, radius: CGFloat)],
                          names: [CGRect], in page: CGRect, under: Bool = false) -> CGRect? {
        let w = text.width + 10, h = text.height + 4, gap = radius + 2
        // At the edge, a name above or under moves in rather than going missing.
        let x = min(max(p.x - w / 2, page.minX + 2), page.maxX - w - 2)
        let above = CGPoint(x: x, y: p.y - gap - h), below = CGPoint(x: x, y: p.y + gap)
        let left = CGPoint(x: p.x - gap - w, y: p.y - h / 2), right = CGPoint(x: p.x + gap, y: p.y - h / 2)
        let beside = p.x < page.midX ? [left, right] : [right, left]
        return ((under ? [below] : []) + [above] + beside + [below]).lazy
            .map { CGRect(origin: $0, size: CGSize(width: w, height: h)) }
            .first { box in
                page.contains(box) && !touches(box, p, radius) && !names.contains { $0.intersects(box) }
                    && !dots.contains { touches(box, $0.center, $0.radius) }
            }
    }

    static func touches(_ box: CGRect, _ dot: CGPoint, _ radius: CGFloat) -> Bool {
        hypot(max(box.minX - dot.x, 0, dot.x - box.maxX), max(box.minY - dot.y, 0, dot.y - box.maxY)) < radius
    }

    /// Where a relay's lines meet the river, and how many it has.
    private struct Join {
        let relay: Int
        let y: CGFloat
        /// Lines for the notes read there, then for the messages.
        let reading: Int, messages: Int
        var lines: Int { reading + messages }
    }

    private mutating func runIn(_ list: [RiverMap.Source]) {
        // Whoever joins later joins on the outside, so no two cross.
        var sides: [[Join]] = [[], []]
        for (i, source) in list.enumerated() where source.flows {
            let p = sources[i]
            let y = min(338, max(120, p.y + 46 + abs(p.x - core.x) * 0.2))
            sides[p.x < core.x ? 0 : 1].append(Join(relay: i, y: y, reading: source.reading ? min(6, 2 + source.people.count / 14) : 0,
                                                      messages: source.messages ? Self.messageLines : 0))
        }
        for k in 0...1 { sides[k].sort { $0.y != $1.y ? $0.y < $1.y : $0.relay < $1.relay } }
        // Every line fits the shape's top edge, and together they fill it from
        // its middle, however the relays are shared between the sides.
        let lines = sides.map { CGFloat($0.map(\.lines).reduce(0, +)) }
        let step = min(1.6, 2 * Self.edge / max(1, lines[0] + lines[1])), shift = (lines[0] - lines[1]) * step / 2
        for (joins, side) in zip(sides, [CGFloat(-1), 1]) {
            var lane = -step / 2
            for join in joins {
                var random = Seeded(list[join.relay].id + "in")
                var strands: [Strand] = []
                for k in 0..<join.lines {
                    lane += step
                    let off = lane * side + shift
                    let isMessages = k >= join.reading
                    var p = Self.curve(sources[join.relay], CGPoint(x: core.x + off, y: join.y))
                    if isMessages, join.reading > 0 { p = Self.apart(p, side) }
                    var y = join.y + 8
                    while y < 345 { p.append(CGPoint(x: core.x + off, y: y)); y += 8 }
                    // Straight down into the top edge.
                    p.append(CGPoint(x: core.x + off, y: 345))
                    p.append(CGPoint(x: core.x + off, y: core.y - 54))
                    strands.append(Strand(p, relay: join.relay, messages: isMessages, phase: random.next(in: 0...6.28)))
                }
                // The follows post there: they are on the lines you read.
                var read = Array(strands.prefix(join.reading))
                Self.seat(list[join.relay].people, on: &read)
                inflow += read + strands.dropFirst(join.reading)
            }
        }
    }

    // MARK: The bottom

    /// More relays than one row holds on a phone, from -1 to 1 across, and
    /// the row. The same spots as Android's river.
    private static let outSpots: [Int: [(across: CGFloat, row: Int)]] = [
        4: [(-1, 0), (-0.5, 1), (0.5, 1), (1, 0)],
        5: [(-1, 0), (-0.5, 1), (0, 0), (0.5, 1), (1, 0)],
        6: [(-1, 0), (-0.75, 1), (-0.46, 2), (0.46, 2), (0.75, 1), (1, 0)],
        7: [(-1, 0), (-0.75, 1), (-0.46, 2), (0, 0), (0.46, 2), (0.75, 1), (1, 0)],
    ]

    /// Mirrored left and right, none straight under another.
    private mutating func placeOutlets(_ count: Int) {
        guard count > 0 else { return }
        let columns = max(1, Int((width - 40) / 112)), half = (width - 120) / 2
        func fromEnd(_ i: Int) -> Int { min(i, count - 1 - i) }
        if count <= columns {
            let pitch = min(220, 2 * half / CGFloat(max(1, count - 1)))
            outlets = (0..<count).map { i in
                // Close neighbours sit a little higher and lower, so names have room.
                CGPoint(x: core.x + (CGFloat(i) - CGFloat(count - 1) / 2) * pitch, y: pitch < 150 && fromEnd(i) % 2 == 1 ? 684 : 650)
            }
            return
        }
        // Past those, evenly across, stepping down from both sides.
        let spots = (columns == 3 ? Self.outSpots[count] : nil)
            ?? (0..<count).map { (2 * CGFloat($0) / CGFloat(count - 1) - 1, fromEnd($0) % 3) }
        let two = spots.allSatisfy { $0.row < 2 }
        outlets = spots.map { CGPoint(x: core.x + $0.across * half, y: two ? 606 + 52 * CGFloat($0.row) : 596 + 50 * CGFloat($0.row)) }
    }

    private mutating func runOut(_ list: [RiverMap.Outlet]) {
        // Left to right along the bottom edge as the relays stand, so no two cross.
        let order = list.indices.sorted { (outlets[$0].x, $0) < (outlets[$1].x, $1) }
        let lines = Self.linesOut, total = CGFloat(max(1, list.count * lines - 1))
        for (rank, i) in order.enumerated() {
            let outlet = list[i], end = outlets[i]
            var random = Seeded(outlet.id + "out")
            var strands: [Strand] = [], starts: [CGFloat] = []
            for k in 0..<lines {
                let l = (CGFloat(k) - 3) / 3
                let x = core.x + (CGFloat(rank * lines + k) / total - 0.5) * 2 * Self.edge
                // Straight out of the bottom edge, then over to its relay.
                var p = [CGPoint(x: x, y: core.y + 54), CGPoint(x: x, y: 512)]
                p += Self.curve(p[1], CGPoint(x: end.x + l * 3, y: end.y), 28).dropFirst()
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

    /// Bends message lines away from the read lines of the same relay on the
    /// way over, so both colors show. Both ends stay where they are.
    private static func apart(_ line: [CGPoint], _ side: CGFloat) -> [CGPoint] {
        line.enumerated().map { i, p in
            let bend = sin(.pi * CGFloat(i) / CGFloat(line.count - 1))
            return CGPoint(x: p.x + side * 7 * bend, y: p.y + 7 * bend)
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
