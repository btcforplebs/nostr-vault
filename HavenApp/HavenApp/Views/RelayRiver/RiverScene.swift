import SwiftUI

/// The river's moving parts: its camera, the notes on their way in, and the
/// frame clock, which sleeps like the globe's when nothing moves.
@MainActor
final class RiverScene: ObservableObject {
    /// The clock runs. It stops `sleepAfter` the last touch or note.
    @Published private(set) var awake = true
    /// What is in the middle of the screen, for the picker's title.
    @Published private(set) var place = RiverPlace.all

    /// One real note on its way in from the relay that sent it.
    struct Flight {
        let strand: Int
        let born: TimeInterval
    }

    var camera = RiverCamera()
    /// The middle: one shape, or open with its devices in it.
    @Published private(set) var isOpen = false
    /// On its way between the two, 0 to 1.
    private(set) var openness: CGFloat = 0
    private(set) var layout = RiverLayout(RiverMap(), width: 402)
    private(set) var map = RiverMap()
    private(set) var flights: [Flight] = []
    /// How far the current has run: it stops, and carries on from there.
    private(set) var current: Double = 0
    private(set) var now: TimeInterval = 0
    var reduceMotion = false
    /// Off in Low Power Mode, like the globe's drift.
    var drifts = true

    private var strands: [String: [Int]] = [:]
    private var waiting: [Int] = []
    private var lastTick: TimeInterval?
    private var lastTouch = Date.timeIntervalSinceReferenceDate
    private var nextStrand = 0
    private var released: TimeInterval = 0

    /// A note's points a second, in the world's own points.
    static let speed: CGFloat = 95
    /// Notes on the river at once, and how many set out a second: a feed
    /// opening brings hundreds together. The rest are not drawn.
    static let maxFlights = 160, perSecond = 30.0, maxWaiting = 60

    func load(_ map: RiverMap, width: CGFloat) {
        guard map != self.map || width != layout.width else { return }
        // Devices and group relays coming and going must not move the relays' notes.
        let keeps = map.sources == self.map.sources && width == layout.width
        let sameWidth = width == layout.width
        if !sameWidth { camera.center.x += (width - layout.width) / 2 }
        let seats = sameWidth ? Dictionary(zip(self.map.sources.map(\.id), layout.sources), uniquingKeysWith: { a, _ in a }) : [:]
        self.map = map
        layout = RiverLayout(map, width: width, seats: seats)
        if !keeps {
            flights = []
            waiting = []
            strands = [:]
            // What it hears is the feed's, so no note rides a message line.
            for (i, strand) in layout.inflow.enumerated() where !strand.messages { strands[map.sources[strand.relay].id, default: []].append(i) }
        }
        wake()
    }

    /// Notes that just came in, by relay.
    func arrive(_ counts: [String: Int]) {
        guard !reduceMotion else { return }
        for (relay, count) in counts {
            guard let lines = strands[relay], !lines.isEmpty else { continue }
            for _ in 0..<min(count, Self.maxWaiting - waiting.count) {
                nextStrand &+= 1
                waiting.append(lines[nextStrand % lines.count])
            }
        }
        if !waiting.isEmpty { wake(touch: false) }
    }

    func touch() { wake() }

    private func wake(touch: Bool = true) {
        if touch { lastTouch = Date.timeIntervalSinceReferenceDate }
        guard !awake else { return }
        lastTick = nil
        awake = true
    }

    func dropNotes() {
        flights = []
        waiting = []
    }

    /// Opens the middle and goes up to it.
    func open(in size: CGSize) {
        isOpen = true
        if reduceMotion { openness = 1 }
        camera.fly(to: layout.core, zoom: RiverPlace.openZoom(in: size), animated: !reduceMotion)
        wake()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if reduceMotion { openness = 0 }
        wake()
    }

    func fly(to place: RiverPlace, in size: CGSize) {
        guard let target = place.target(layout, in: size) else { return }
        close()
        camera.fly(to: target.center, zoom: target.zoom, animated: !reduceMotion)
        wake()
    }

    func tick(now: TimeInterval, in size: CGSize) {
        let dt = lastTick.map { min(0.05, max(0, now - $0)) } ?? 0
        lastTick = now
        self.now = now
        camera.step(dt: dt)
        let goal: CGFloat = isOpen ? 1 : 0
        openness += (goal - openness) * (1 - exp(-CGFloat(dt) * 8))
        if abs(goal - openness) < 0.004 { openness = goal }
        // Zoomed back out, it is one shape again.
        let leaves = isOpen && camera.heading.zoom < RiverPlace.openZoom(in: size) * 0.7
        let resting = now - lastTouch > GlobeCamera.sleepAfter
        let flows = drifts && !reduceMotion && (!resting || !flights.isEmpty || !waiting.isEmpty)
        if flows { current += dt }
        flights.removeAll { CGFloat(now - $0.born) * Self.speed > layout.inflow[$0.strand].length }
        if !waiting.isEmpty, flights.count < Self.maxFlights, now - released >= 1 / Self.perSecond {
            released = now
            flights.append(Flight(strand: waiting.removeFirst(), born: now))
        }
        let place = RiverPlace.at(camera, layout, in: size)
        let done = !flows && now - lastTouch > 0.6 && !camera.flying && openness == goal && flights.isEmpty && waiting.isEmpty
        guard place != self.place || leaves || (done && awake) else { return }
        // Not from inside the draw: publishing mid-update is undefined.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.place != place { self.place = place }
            if leaves { self.close() }
            if done, self.awake, self.lastTick == now { self.awake = false }
        }
    }

    // MARK: Taps

    /// On the shape in the middle, as big as it is now.
    func inShape(_ point: CGPoint, in size: CGSize) -> Bool {
        let r = isOpen ? RiverLayout.openRadius : RiverLayout.shapeRadius
        return !map.devices.isEmpty && RiverLayout.distance(camera.world(point, in: size), layout.core) < r
    }

    /// What a tap lands on, within a fingertip.
    func hit(_ point: CGPoint, in size: CGSize) -> RiverPick? {
        let scale = camera.scale(in: size)
        func gap(_ p: CGPoint) -> CGFloat { RiverLayout.distance(camera.screen(p, in: size), point) }
        func nearest(_ points: [CGPoint], reach: (Int) -> CGFloat) -> Int? {
            points.indices.filter { gap(points[$0]) < reach($0) }.min { gap(points[$0]) < gap(points[$1]) }
        }
        if isOpen, let i = nearest(layout.devices, reach: { _ in max(22, RiverLayout.coreRadius * scale) }) { return .device(map.devices[i].id) }
        if inShape(point, in: size) { return nil }
        if let i = nearest(layout.groups.map(\.center), reach: { max(22, self.layout.groups[$0].radius * scale) }) {
            return .groupRelay(map.groupRelays[i].id)
        }
        if let i = nearest(layout.outlets, reach: { _ in 28 }) { return .outlet(map.outlets[i].id) }
        // A relay with a stream wins over a faint one beside it.
        let flowing = map.sources.prefix { $0.flows }.count
        if let i = nearest(Array(layout.sources.prefix(flowing)), reach: { _ in 26 }) ?? nearest(layout.sources, reach: { _ in 18 }) {
            return .source(map.sources[i].id)
        }
        return nil
    }
}

/// What was tapped. By key, so it stays right as the map changes.
enum RiverPick: Equatable {
    case source(String), outlet(String), groupRelay(String), device(String)

    /// The relay it is about: lit at both ends when it is at both.
    var relay: String? {
        switch self {
        case .source(let id), .outlet(let id): return id
        case .groupRelay, .device: return nil
        }
    }
}

/// The places the picker and a swipe go to.
enum RiverPlace: CaseIterable, Equatable {
    case all, comingIn, devices, groupsLeft, groupsRight, goingOut

    var title: String {
        switch self {
        case .all: return "All relays"
        case .comingIn: return "Coming in"
        case .devices: return "Your devices"
        case .groupsLeft, .groupsRight: return "Group relays"
        case .goingOut: return "Going out"
        }
    }

    var menuTitle: String {
        switch self {
        case .groupsLeft: return "Group relays, left"
        case .groupsRight: return "Group relays, right"
        default: return title
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "water.waves"
        case .comingIn: return "arrow.down.to.line"
        case .devices: return "archivebox"
        case .groupsLeft, .groupsRight: return "server.rack"
        case .goingOut: return "arrow.up.forward"
        }
    }

    /// Only places with something in them are offered.
    func shows(_ map: RiverMap) -> Bool {
        switch self {
        case .all, .devices: return true
        case .comingIn: return !map.sources.isEmpty
        case .goingOut: return !map.outlets.isEmpty
        case .groupsLeft: return !map.groupRelays.isEmpty
        case .groupsRight: return map.groupRelays.count > 1
        }
    }

    /// The open shape fills the screen's width.
    static func openZoom(in size: CGSize) -> CGFloat {
        let r = RiverLayout.openRadius
        return min(2.6, max(1.6, RiverCamera.fit(CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), in: size)))
    }

    func target(_ layout: RiverLayout, in size: CGSize) -> (center: CGPoint, zoom: CGFloat)? {
        let core = layout.core
        switch self {
        case .all: return (core, 1)
        // The middle's name stays above My Relays and the dock.
        case .comingIn: return (CGPoint(x: core.x, y: 285), 1.6)
        case .devices: return (core, Self.openZoom(in: size))
        case .goingOut: return (CGPoint(x: core.x, y: 622), 1.25)
        case .groupsLeft, .groupsRight:
            let left = self == .groupsLeft
            let circles = layout.groups.filter { ($0.center.x < core.x) == left }
            guard var box = circles.first.map(Self.box) else { return nil }
            for circle in circles.dropFirst() { box = box.union(Self.box(circle)) }
            return (CGPoint(x: box.midX, y: box.midY), min(4, max(1.6, RiverCamera.fit(box, in: size))))
        }
    }

    /// A group relay's circle with room for its name.
    private static func box(_ circle: (center: CGPoint, radius: CGFloat)) -> CGRect {
        CGRect(x: circle.center.x, y: circle.center.y + 4, width: 0, height: 0)
            .insetBy(dx: -circle.radius - 16, dy: -circle.radius - 14)
    }

    /// Where the camera is looking, or heading.
    static func at(_ camera: RiverCamera, _ layout: RiverLayout, in size: CGSize) -> RiverPlace {
        let (c, z) = camera.heading, core = layout.core
        if z < 1.15 { return .all }
        if abs(c.y - core.y) < 100 {
            let aside = abs(c.x - core.x) > 60 && !layout.groups.isEmpty
            return aside ? (c.x < core.x ? .groupsLeft : .groupsRight) : .devices
        }
        return c.y < core.y ? .comingIn : .goingOut
    }
}
