import SwiftUI
import Combine
import simd
#if canImport(UIKit)
import UIKit
#endif

/// Everything the globe draws, as flat arrays so a frame is one pass with no
/// lookups. Mutated by the frame clock; only `awake` and `faceKeys` publish.
@MainActor
final class GlobeScene: ObservableObject {
    enum Kind { case ring, mutual, haze, closeHaze, bridge, via }

    /// False once nothing moves: the frame clock stops until a touch or new data.
    @Published private(set) var awake = true
    /// Who is drawn with a picture: the core, the author, and the faces.
    @Published private(set) var faceKeys: [String] = []
    /// A finger is turning the globe or its flick is still spinning: the
    /// clock runs at full rate. A storm of arrivals draws at 60, and drift,
    /// settling and a few arcs at 30, which keeps the phone cool.
    @Published private(set) var frameRate: GlobeArcs.FrameRate = .slow

    /// Pictures are drawn from a symbol this size, scaled to each face.
    static let pictureSize: CGFloat = 64
    /// Upright on a phone the globe fills the width; iPad and Mac keep their framing.
    static let isPhone: Bool = {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }()
    /// A new globe fades and glides in over this long, then holds still.
    private static let settleTime: TimeInterval = 1.8

    var camera = GlobeCamera()
    var reduceMotion = false
    private(set) var center = ""
    private(set) var hasLoaded = false
    private var author = ""
    private var me = ""
    private var bridges: [String] = []
    private var chains: [TrustMap.Chain] = []
    private var faces: [String] = []
    /// Faces that are follows on someone's own globe: drawn in the ring's colour.
    private var ringFaceSet: Set<String> = []
    /// Faces on the outer shells for the picked layer: drawn in the shell's colour.
    private var layerFaceSet: Set<String> = []
    /// With Everyone picked the shells' faces are a small, dim few that give
    /// way to your follows' faces.
    private var dimLayerFaces = false
    /// How far the shells' faces are dimmed and shrunk, easing toward
    /// `dimLayerFaces`, so a layer change doesn't pop every face's size.
    private var layerDim = 0.0
    /// Faces drawn with a picture last frame, so they keep their seat.
    private var seated: Set<String> = []
    /// Who is live, and their ring's colour (`WotLiveLens`): a face like any
    /// other with a still ring round it. `liveFaces` had no face of their own.
    private var live: [String: Color] = [:]
    private var liveFaces: [String] = []
    /// Names under faces and stars. The WOT tab's globe has none: they
    /// came and went as it turned (Logen, 10/14). A post's globe keeps them.
    var showsNames = true
    private var direct = false
    /// Who the core follows, for a direct thread to the traced person.
    private var ring: Set<String> = []
    /// The trust card's person on the WOT tab. The globe stays on you, so they
    /// take the author's place: threads run from you through `traceBridges`.
    private var traceTarget: String?
    private var traceBridges: [String] = []
    /// The traced person and their bridges: lit whatever layer is picked.
    private var traced: Set<String> = []
    /// A traced person who had no star of their own (found by search).
    private var tracedStar: String?
    /// How brightly your follows (x), the Close shell (y) and the rest of the
    /// shell (z) are drawn, easing toward the picked layer's
    /// (`TrustMap.layerWeights`).
    private var weights = SIMD3<Double>(1, 1, 1)
    private var weightTarget = SIMD3<Double>(1, 1, 1)
    /// Who the filter icons light, easing from `filterFrom` to `filterTo`
    /// as `filterMix` runs 0 to 1. nil lights everyone.
    private var filterFrom: Set<String>?
    private var filterTo: Set<String>?
    private var filterMix = 1.0
    private static let filterFade: TimeInterval = 0.35

    private var keys: [String] = []
    private var dirs: [SIMD3<Double>] = []
    private var kinds: [Kind] = []
    private var isFace: [Bool] = []
    private var radius: [Double] = []
    private var radiusTarget: [Double] = []
    private var alpha: [Double] = []
    private var alphaTarget: [Double] = []
    private var index: [String: Int] = [:]
    /// Each star's lit flags, by index: worked out when the data changes so
    /// a frame never compares keys.
    private var light = TrustMap.StarLight()

    private var born: TimeInterval = 0
    private var threadsBorn: TimeInterval = 0
    private var threadProgress = 1.0
    private var settling = false
    private var lastTick: TimeInterval?
    /// Each face's seat, fading in and out (`GlobeEdge.seat`), the last
    /// frame's step, and whether a seat is still fading (keeps the clock up).
    private var seatFade: [String: Double] = [:]
    private var lastDt = 0.0
    private var facesFading = false
    private var sleepQueued = false

    /// Live arrival arcs: notes flying across the globe as they reach the
    /// relay, while the bar's switch is on.
    private var board = GlobeArcs.Board()
    private var liveArcs = false
    /// People drawn with a picture because a line is on them.
    private var arcKeys: Set<String> = []
    private var arcKeysQueued = false
    /// When the arc faces last changed: in a storm they change at most
    /// every `GlobeArcs.faceRefresh`, since each change redraws the pictures.
    private var arcKeysSynced: TimeInterval = -.infinity
    private var arcKeysStale = false
    /// The frame clock's time, for drawing the arcs where it left them.
    private var now: TimeInterval = 0

    // MARK: Data

    func load(_ frame: TrustWebView.Frame, me: String, author: String, myFollows: Set<String>, haze: [String],
              closeHaze: Set<String> = [], ringFaces: [String] = [], layerFaces: [String] = [],
              layer: TrustMap.Layer = .everyone) {
        let now = Date.timeIntervalSinceReferenceDate
        let newCenter = !hasLoaded || frame.center != center
        self.me = me
        self.author = author
        center = frame.center

        // Every star's shell and look for this core. `haze` is the core's own
        // web: yours on your globe, theirs on someone else's, so moving onto
        // someone shows their web as if they were you. Each star keeps its
        // direction, so re-centering only glides people in or out.
        let bridgeSet = Set(frame.bridges)
        var want: [String: (Kind, Double)] = [:]
        // Close people sit on their own shell, nearer than the rest.
        func shell(close: Bool) -> (Kind, Double) {
            close ? (.closeHaze, TrustMap.closeRadius) : (.haze, TrustMap.outerRadius)
        }
        for key in haze { want[key] = shell(close: closeHaze.contains(key)) }
        // Close is who someone is, not which layer is picked: a Close face past
        // the shell's cap keeps its shell when the layer changes.
        func wasClose(_ key: String) -> Bool { index[key].map { kinds[$0] == .closeHaze } ?? false }
        // On someone else's globe you're one of the stars.
        if frame.center != me { want[me] = (.bridge, TrustMap.outerRadius) }
        for key in frame.ring {
            let kind: Kind = bridgeSet.contains(key) ? .bridge
                : frame.center != me && myFollows.contains(key) ? .mutual : .ring
            want[key] = (kind, TrustMap.ringRadius)
        }
        for chain in frame.chains ?? [] where want[chain.via]?.0 != .bridge {
            want[chain.via] = (.via, TrustMap.outerRadius)
        }
        // A bridge the ring snapshot missed (the follow list changed or
        // loaded late) still gets its star and thread.
        for key in frame.bridges where want[key] == nil { want[key] = (.bridge, TrustMap.ringRadius) }
        want[author] = (.bridge, TrustMap.authorRadius)
        want[frame.center] = (.ring, 0)
        if let tracedStar, want[tracedStar] == nil { want[tracedStar] = (.bridge, TrustMap.outerRadius) }
        // A layer's face may be past the shell's cap: it still gets its star.
        for key in layerFaces where want[key] == nil {
            want[key] = shell(close: layer == .close || closeHaze.contains(key) || (!newCenter && wasClose(key)))
        }

        for i in keys.indices where want[keys[i]] == nil {
            radiusTarget[i] = TrustMap.leavingRadius(from: radius[i], newCenter: newCenter)
            alphaTarget[i] = 0
        }
        for (key, (kind, r)) in want {
            if let i = index[key] {
                kinds[i] = kind
                radiusTarget[i] = r
                alphaTarget[i] = 1
            } else {
                index[key] = keys.count
                keys.append(key)
                dirs.append(TrustMap.direction(of: key))
                kinds.append(kind)
                isFace.append(false)
                radius.append(r)
                radiusTarget.append(r)
                alpha.append(0)
                alphaTarget.append(1)
            }
        }

        direct = frame.center != author && frame.ring.contains(author)
        ring = Set(frame.ring)
        bridges = frame.center == author ? [] : frame.bridges
        chains = frame.chains ?? []
        var shown: [String] = []
        var taken: Set<String> = [frame.center, author]
        // On someone else's globe you're one of the stars: keep your face.
        if frame.center != me, taken.insert(me).inserted { shown.append(me) }
        for key in TrustMap.spread(bridges, count: TrustGlobeCanvas.maxFaces) where taken.insert(key).inserted {
            shown.append(key)
        }
        for chain in chains.prefix(TrustMap.shownChains) {
            for key in [chain.bridge, chain.via] where taken.insert(key).inserted { shown.append(key) }
        }
        // Whoever is in the middle, their follows get the faces left over
        // from the paths, so the globe opens with pictures.
        let ringSet = Set(frame.ring)
        ringFaceSet = []
        for key in ringFaces where ringSet.contains(key) && taken.insert(key).inserted {
            shown.append(key)
            ringFaceSet.insert(key)
        }
        layerFaceSet = []
        dimLayerFaces = layer == .everyone
        for key in layerFaces where taken.insert(key).inserted {
            shown.append(key)
            layerFaceSet.insert(key)
        }
        faces = shown
        seatFaces()
        relight()

        born = now
        settling = true
        if newCenter {
            // Only a new globe draws its threads in. Moving onto someone keeps
            // them: they ride along with the stars as those glide.
            if !hasLoaded {
                threadsBorn = now
                threadProgress = reduceMotion ? 1 : 0
            }
            let target = GlobeCamera.facing(TrustMap.direction(of: frame.center == author ? frame.center : author))
            if hasLoaded {
                camera.fly(to: target, at: now)
            } else {
                // Opens already turned to show the paths.
                camera.orientation = target
                camera.touch(at: now)
            }
        }
        // A new globe opens with its faces already the right size.
        if !hasLoaded { layerDim = dimLayerFaces && filterTo == nil ? 1 : 0 }
        hasLoaded = true
        if reduceMotion { settle() }
        wake()
    }

    /// Who is drawn with a picture. While a person is traced only they and
    /// their bridges are; the rest keep their symbols for when the card closes.
    private func seatFaces() {
        var symbols = (center == author ? [author] : [center, author]) + faces
        let traced = traceTarget.map { [$0] + traceBridges } ?? []
        for key in traced where !symbols.contains(key) { symbols.append(key) }
        for key in arcKeys.sorted() where !symbols.contains(key) { symbols.append(key) }
        let own = Set([center, author] + faces)
        liveFaces = live.keys.filter { index[$0] != nil && !own.contains($0) }.sorted()
        for key in liveFaces where !symbols.contains(key) { symbols.append(key) }
        let pictured = Set([center] + (traceTarget == nil ? [author] + faces + liveFaces : traced))
        for i in keys.indices { isFace[i] = pictured.contains(keys[i]) }
        if faceKeys != symbols { faceKeys = symbols }
    }

    /// Rings whoever is live. The clock wakes only for the change.
    func setLive(_ next: [String: Color]) {
        guard next != live else { return }
        live = next
        seatFaces()
        wake()
    }

    /// Draws the threads from the core to `key` through `bridges`, or drops
    /// them for nil. The core and the author stay where they are.
    func trace(to key: String?, through bridges: [String]) {
        let target = key == center ? nil : key
        let through = target == nil ? [] : bridges.filter { $0 != center && $0 != target }
        guard target != traceTarget || through != traceBridges else { return }
        let now = Date.timeIntervalSinceReferenceDate
        if let old = tracedStar, old != target, let i = index[old] {
            alphaTarget[i] = 0
            tracedStar = nil
        }
        if let target, index[target] == nil {
            index[target] = keys.count
            keys.append(target)
            dirs.append(TrustMap.direction(of: target))
            kinds.append(.bridge)
            isFace.append(false)
            radius.append(TrustMap.outerRadius)
            radiusTarget.append(TrustMap.outerRadius)
            alpha.append(0)
            alphaTarget.append(1)
            tracedStar = target
        }
        traceTarget = target
        traceBridges = through
        traced = target.map { Set([$0] + through) } ?? []
        seatFaces()
        relight()
        // A new path draws in; closing one leaves the rest as they were.
        if target != nil {
            threadsBorn = now
            threadProgress = reduceMotion ? 1 : 0
        }
        born = now
        settling = true
        if reduceMotion { settle() }
        wake()
    }

    /// Turn toward someone tapped, before their globe has loaded.
    /// `on` is where they sit when that is not their spot on this globe
    /// (a picked hop's sphere, `GlobeHopSphere.direction`).
    func turn(to key: String, on direction: SIMD3<Double>? = nil) {
        camera.fly(to: GlobeCamera.facing(direction ?? TrustMap.direction(of: key)), at: Date.timeIntervalSinceReferenceDate)
        wake()
    }

    func reset() {
        let target = center == author ? center : author
        camera.fly(to: GlobeCamera.facing(TrustMap.direction(of: target)), at: Date.timeIntervalSinceReferenceDate)
        wake()
    }

    /// How brightly star `i` is drawn for the picked layer. The core, the
    /// author and a traced path are always lit.
    private func weight(_ i: Int) -> Double {
        if light.pinned[i] { return 1 }
        let lit = light.filter(i, mix: filterMix)
        switch kinds[i] {
        case .haze: return weights.z * lit
        case .closeHaze: return weights.y * lit
        default: return weights.x * lit
        }
    }

    /// Lights who the filters match and sets the rest back. Nothing is reloaded.
    func filter(_ lit: Set<String>?) {
        guard lit != filterTo else { return }
        filterFrom = filterTo
        filterTo = lit
        filterMix = reduceMotion ? 1 : 0
        relight()
        wake()
    }

    /// Lights one layer and hides the rest. Nothing is reloaded. A hop
    /// layer zooms out to its ring when `zoomsToRings` (your own globe).
    func focus(_ layer: TrustMap.Layer, zoomsToRings: Bool = false) {
        weightTarget = TrustMap.layerWeights(layer)
        if reduceMotion { weights = weightTarget }
        let target = zoomsToRings ? GlobeRingZoom.level(hop: layer.hop) : 0
        // A hop's sphere puts its best people on the side that faces you at
        // rest (`GlobeSphereField.pole`): turn back to rest as it zooms out.
        if target > 0, target != ringZoomTarget, hasLoaded { reset() }
        ringZoomTarget = target
        if reduceMotion { ringZoom = ringZoomTarget }
        wake()
    }

    /// How far the globe is zoomed out to an outer ring (`GlobeRingZoom`),
    /// easing toward the picked hop's level.
    private(set) var ringZoom = 0.0
    private var ringZoomTarget = 0.0

    /// A finger on the globe or the spin it left: full rate. A busy sky: 60.
    private var wantedRate: GlobeArcs.FrameRate {
        .pick(finger: camera.dragging || camera.spin != .zero, busy: board.isBusy)
    }

    /// Works out each star's lit flags again, after the stars, the core,
    /// the author, the traced path or the filter change.
    private func relight() {
        light = TrustMap.StarLight(keys: keys, pinned: Set([center, author]).union(traced),
                                   from: filterFrom, to: filterTo)
    }

    func wake() {
        sleepQueued = false
        let rate = wantedRate
        if frameRate != rate { frameRate = rate }
        if !awake {
            lastTick = nil
            awake = true
        }
    }

    // MARK: Live arcs

    /// Turns the arrival arcs on or off. Off clears what is on the globe.
    func setLiveArcs(_ on: Bool) {
        guard on != liveArcs else { return }
        liveArcs = on
        if !on {
            board.clear()
            syncArcKeys()
        }
        wake()
    }

    /// A note reached the relay: it takes its turn on the globe. The board
    /// keeps only what is waiting or on a line, so this stays small.
    /// While the spin is paused nothing new flies: it is dropped,
    /// not held, so a touch that starts the spin again brings no burst.
    func arrive(_ arrival: GlobeArcs.Arrival) {
        guard liveArcs, hasLoaded, !camera.spinPaused(now: Date.timeIntervalSinceReferenceDate) else { return }
        board.add(arrival)
        wake()
    }

    /// Lines on the globe now, for the debug readout.
    var arcsInFlight: Int { board.lines.count }

    /// Who the arcs need pictures for: the ends of the newest lines.
    private var arcPeople: Set<String> {
        Set(board.faceKeys(limit: GlobeArcs.maxArcFaces, except: center))
    }

    private func syncArcKeys() {
        let keys = arcPeople
        guard keys != arcKeys else { return }
        // Pictures only for who gets a face, not for every arrival.
        let joined = keys.subtracting(arcKeys)
        if !joined.isEmpty { NostrService.shared.fetchMissingProfiles(for: Array(joined)) }
        arcKeys = keys
        seatFaces()
    }

    // MARK: Frame clock

    func tick(now: TimeInterval) {
        let dt = lastTick.map { min(GlobeCamera.maxStep, max(0, now - $0)) } ?? 0
        lastTick = now
        lastDt = dt
        camera.step(dt: dt, now: now, reduceMotion: reduceMotion)
        if filterMix < 1 {
            filterMix = min(1, filterMix + dt / Self.filterFade)
            if filterMix >= 1 { filterFrom = nil }
        }
        let dimTarget = dimLayerFaces && filterTo == nil ? 1.0 : 0
        if layerDim != dimTarget {
            layerDim += (dimTarget - layerDim) * (1 - exp(-dt * 8))
            if abs(dimTarget - layerDim) < 0.005 || reduceMotion { layerDim = dimTarget }
        }
        self.now = now
        let arcsBefore = board.lines.count
        let released = board.step(now: now, me: me)
        if board.lines.count != arcsBefore || !released.isEmpty { arcKeysStale = true }
        let facesDue = !board.isBusy || now - arcKeysSynced >= GlobeArcs.faceRefresh
        if arcKeysStale, facesDue, !arcKeysQueued {
            arcKeysStale = false
            arcKeysSynced = now
            // Not from inside the draw: the pictures publish on the next turn.
            arcKeysQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.arcKeysQueued = false
                self.syncArcKeys()
            }
        }
        if ringZoom != ringZoomTarget {
            // About a second each way, slowing into the ring.
            ringZoom += (ringZoomTarget - ringZoom) * (1 - exp(-dt * 4.5))
            if abs(ringZoomTarget - ringZoom) < 0.002 || reduceMotion { ringZoom = ringZoomTarget }
        }
        let fading = weights != weightTarget || filterMix < 1 || layerDim != dimTarget || facesFading
            || ringZoom != ringZoomTarget
        if weights != weightTarget {
            weights += (weightTarget - weights) * (1 - exp(-dt * 8))
            if simd_reduce_max(abs(weightTarget - weights)) < 0.005 { weights = weightTarget }
        }
        if settling {
            let age = now - born
            let glide = 1 - exp(-dt * 7), fade = 1 - exp(-dt * 6)
            for i in keys.indices {
                radius[i] += (radiusTarget[i] - radius[i]) * glide
                // Sweep in by direction so the shell fills like a wave, not a pop.
                if age > (dirs[i].x + 1) * 0.12 { alpha[i] += (alphaTarget[i] - alpha[i]) * fade }
            }
            threadProgress = min(1, max(0, (now - threadsBorn - 0.35) / 0.55))
            if age > Self.settleTime { settle() }
        }
        let cameraWants = camera.wantsFrames(now: now, reduceMotion: reduceMotion)
        let still = !settling && !fading && !cameraWants
        if wantedRate != frameRate {
            // Not from inside the draw: the rate publishes on the next turn.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let rate = self.wantedRate
                if self.frameRate != rate { self.frameRate = rate }
            }
        }
        if still, board.isIdle, awake, !sleepQueued {
            // Not from inside the draw: publishing mid-update is undefined.
            sleepQueued = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sleepQueued else { return }
                self.sleepQueued = false
                self.awake = false
            }
        }
    }

    /// Land every star where it's heading and drop the ones that faded out.
    private func settle() {
        radius = radiusTarget
        alpha = alphaTarget
        threadProgress = 1
        settling = false
        let keep = keys.indices.filter { alphaTarget[$0] > 0 }
        guard keep.count < keys.count else { return }
        keys = keep.map { keys[$0] }
        dirs = keep.map { dirs[$0] }
        kinds = keep.map { kinds[$0] }
        isFace = keep.map { isFace[$0] }
        radius = keep.map { radius[$0] }
        radiusTarget = keep.map { radiusTarget[$0] }
        alpha = keep.map { alpha[$0] }
        alphaTarget = keep.map { alphaTarget[$0] }
        index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        relight()
    }

    // MARK: Projection

    struct Projected {
        let point: CGPoint
        /// Toward the viewer: about −1.6 (back of the outer shell) to 1.6.
        let depth: Double
        let scale: Double
        /// 0 at the back of the globe, 1 at the front.
        var front: Double { min(1, max(0, (depth + 1.7) / 3.4)) }
    }

    /// One camera's projection, worked out once per frame.
    private struct Projector {
        let turn: simd_double3x3
        /// Toward the viewer, in the globe's own space.
        var facing: SIMD3<Double> { turn.transpose * SIMD3(0, 0, 1) }
        let cameraZ: Double
        let unit: Double
        let mid: CGPoint

        init(_ camera: GlobeCamera, size: CGSize) {
            turn = simd_double3x3(camera.orientation)
            cameraZ = GlobeCamera.distance / camera.zoom
            unit = GlobeCamera.unit(for: size, phone: GlobeScene.isPhone)
            mid = CGPoint(x: size.width / 2, y: size.height / 2)
        }

        func callAsFunction(_ p: SIMD3<Double>) -> Projected? {
            let v = turn * p
            let gap = cameraZ - v.z
            // Zoomed in, the outer shell passes the camera: drop what's behind the lens.
            guard gap >= 0.45 else { return nil }
            let s = 1 / gap
            return Projected(point: CGPoint(x: mid.x + v.x * s * unit, y: mid.y - v.y * s * unit),
                             depth: v.z, scale: s * cameraZ)
        }
    }

    private func position(_ key: String, _ project: Projector) -> Projected? {
        guard let i = index[key] else { return nil }
        return project(dirs[i] * radius[i])
    }

    /// Closest front-facing face to a tap, within reach of a fingertip.
    /// Zoomed in, plain stars can be tapped too.
    func hit(_ point: CGPoint, in size: CGSize) -> String? {
        let project = Projector(camera, size: size)
        // Zoomed out to a ring, the globe is drawn shrunk in place (`innerTransform`).
        let nested = GlobeRingZoom.innerTransform(level: ringZoom, size: size)
        let shrink = nested.a, point = point.applying(nested.inverted())
        var best: (key: String, distance: CGFloat)?
        func consider(_ i: Int, reach: CGFloat) {
            guard alpha[i] * min(1, weight(i)) > 0.5, let p = project(dirs[i] * radius[i]), p.depth > -0.15 else { return }
            let d = hypot(p.point.x - point.x, p.point.y - point.y)
            // Reach is a fingertip on screen, so it grows as the globe shrinks.
            if d < reach / shrink, d < (best?.distance ?? .infinity) { best = (keys[i], d) }
        }
        for i in keys.indices where isFace[i] { consider(i, reach: 30) }
        if best == nil, camera.zoom >= Self.starTapZoom {
            for i in keys.indices where !isFace[i] && kinds[i] != .haze && kinds[i] != .closeHaze { consider(i, reach: 16) }
        }
        return best?.key
    }

    /// Where `key` (or the core, when nil) is drawn on screen, zoom-out
    /// nesting included, and how far toward you (0 back, 1 front). Nil when
    /// they are not on this globe. For a hop sphere's path (`GlobeChain`).
    func screenPoint(of key: String?, in size: CGSize) -> (point: CGPoint, front: Double)? {
        guard let i = index[key ?? center], key == nil || alpha[i] > 0.05,
              let p = Projector(camera, size: size)(dirs[i] * radius[i]) else { return nil }
        return (p.point.applying(GlobeRingZoom.innerTransform(level: ringZoom, size: size)), p.front)
    }

    /// Zoomed in this far, plain stars can be tapped too, not just faces.
    static let starTapZoom = 1.6

    // MARK: Drawing

    /// Night or day colours; the canvas sets this from `\.globeDay` each frame.
    var ink: GlobeInk = .night
    /// How bright Everyone's few faces past your follows are drawn.
    private static let dimFace = 0.8
    /// Star brightness is rounded to this many steps, so each kind of star
    /// is a handful of fills however many people there are. Fine enough that
    /// the faint haze keeps its front-to-back depth.
    private static let levels = 40
    /// Brightness steps for the threads, front to back.
    private static let threadBands = 12

    /// Draws the globe, shrunk in place and faded while zoomed out to an outer
    /// ring (`GlobeRingZoom.innerTransform`).
    func draw(in context: inout GraphicsContext, size: CGSize, accent: Color, name: (String) -> String) {
        let nested = GlobeRingZoom.innerTransform(level: ringZoom, size: size), shrink = nested.a
        guard shrink < 0.999 else {
            return drawGlobe(in: &context, size: size, shrink: 1, accent: accent, name: name)
        }
        var inner = context
        inner.concatenate(nested)
        inner.opacity *= GlobeRingZoom.innerAlpha(ringZoom)
        drawGlobe(in: &inner, size: size, shrink: shrink, accent: accent, name: name)
    }

    private func drawGlobe(in context: inout GraphicsContext, size: CGSize, shrink: Double, accent: Color,
                           name: (String) -> String) {
        guard hasLoaded, let centerIndex = index[center] else { return }
        let project = Projector(camera, size: size)
        let zoom = camera.zoom
        let k = min(1, min(size.width, size.height) / 620)
        // Shrunk, more of the globe fits: don't cull what now lands on screen.
        let grow = (1 / shrink - 1) / 2
        let view = CGRect(origin: .zero, size: size)
            .insetBy(dx: -8 - size.width * grow, dy: -8 - size.height * grow)
        guard let core = project(dirs[centerIndex] * radius[centerIndex]) else { return }
        // The trust card's person, if any, takes the author's place.
        let author = traceTarget ?? self.author
        let bridges = traceTarget == nil ? self.bridges : traceBridges
        let chains = traceTarget == nil ? self.chains : []
        let faces = traceTarget == nil ? self.faces : traceBridges
        let direct = traceTarget.map { ring.contains($0) } ?? self.direct
        let origin = project(.zero) ?? core
        let coreR = 22 * k * core.scale * min(zoom, 1.8)

        // Glow behind the core.
        context.fill(Path(ellipseIn: CGRect(x: origin.point.x - coreR * 3, y: origin.point.y - coreR * 3,
                                            width: coreR * 6, height: coreR * 6)),
                     with: .radialGradient(Gradient(colors: [accent.opacity(0.32), .clear]),
                                           center: origin.point, startRadius: 0, endRadius: coreR * 3))

        // Stars, bucketed by kind and brightness: one pass, a few fills.
        enum Slot: Int, CaseIterable { case haze, ring, mutual, hot }
        var buckets = Array(repeating: Array(repeating: Path(), count: Self.levels + 1), count: Slot.allCases.count)
        var labelled: [(key: String, at: CGPoint, r: Double, a: Double)] = []
        let namesOut = showsNames && zoom > 2.2
        for i in keys.indices where !isFace[i] {
            let a = alpha[i] * weight(i)
            guard a > 0.02, let p = project(dirs[i] * radius[i]) else { continue }
            guard view.contains(p.point) else { continue }
            let front = p.front
            let slot: Slot, base: Double, size: Double
            switch kinds[i] {
            case .haze: (slot, base, size) = (.haze, 0.06 + 0.16 * front, 1.2)
            // A touch brighter and bigger: close enough to tell apart in the shell.
            case .closeHaze: (slot, base, size) = (.haze, 0.10 + 0.22 * front, 1.4)
            case .ring: (slot, base, size) = (.ring, 0.25 + 0.65 * front, 2.1)
            case .mutual: (slot, base, size) = (.mutual, 0.45 + 0.55 * front, 2.4)
            case .bridge, .via: (slot, base, size) = (.hot, 0.35 + 0.65 * front, 2.8)
            }
            let level = Int((min(1, base * a) * Double(Self.levels)).rounded())
            guard level > 0 else { continue }
            let r = size * p.scale * zoom
            buckets[slot.rawValue][min(Self.levels, level)]
                .addEllipse(in: CGRect(x: p.point.x - r, y: p.point.y - r, width: 2 * r, height: 2 * r))
            if namesOut, slot != .haze, p.depth > 0.6, labelled.count < 200 {
                labelled.append((keys[i], p.point, r, a))
            }
        }
        func fill(_ slot: Slot, _ color: Color) {
            for level in 1...Self.levels where !buckets[slot.rawValue][level].isEmpty {
                context.fill(buckets[slot.rawValue][level],
                             with: .color(color.opacity(Double(level) / Double(Self.levels))))
            }
        }
        fill(.haze, ink.haze)
        fill(.ring, ink.ring)
        fill(.mutual, ink.star)

        // Threads: core → bridge → author, drawn out over half a second.
        // Glow for every front thread goes in one blurred layer.
        let authorP = center == author ? nil : position(author, project)
        if let authorP {
            let t = threadProgress
            let leg1 = min(1, t * 2), leg2 = max(0, t * 2 - 1)
            // Fine bands, and a glow that ramps in over several of them, so a
            // thread turning toward the rim dims in small steps, never pops.
            let bands = Self.threadBands
            var glow = Array(repeating: Path(), count: bands), dashed = Path()
            var strong = Array(repeating: Path(), count: bands), faint = Array(repeating: Path(), count: bands)
            func band(_ front: Double) -> Int { min(bands - 1, max(0, Int(front * Double(bands)))) }
            if direct {
                var p = Path()
                p.move(to: core.point)
                p.addLine(to: lerp(core.point, authorP.point, t))
                strong[bands - 1].addPath(p)
                glow[bands - 1].addPath(p)
            }
            for key in bridges {
                guard let i = index[key], alpha[i] > 0.05, let b = project(dirs[i] * radius[i]) else { continue }
                var inner = Path()
                inner.move(to: core.point)
                inner.addLine(to: lerp(core.point, b.point, leg1))
                faint[band(b.front)].addPath(inner)
                var outer = Path()
                if leg2 > 0 {
                    outer.move(to: b.point)
                    outer.addLine(to: lerp(b.point, authorP.point, leg2))
                    strong[band(b.front)].addPath(outer)
                }
                glow[band(b.front)].addPath(inner)
                glow[band(b.front)].addPath(outer)
            }
            if t >= 1 {
                for chain in chains {
                    guard let b = position(chain.bridge, project), let v = position(chain.via, project) else { continue }
                    dashed.move(to: core.point)
                    dashed.addLine(to: b.point)
                    dashed.addLine(to: v.point)
                    dashed.addLine(to: authorP.point)
                }
            }
            // Glow brightens toward the front, still in one blurred layer.
            func bandFront(_ level: Int) -> Double { (Double(level) + 0.5) / Double(bands) }
            func bandAlpha(_ level: Int) -> Double {
                let front = bandFront(level)
                return 0.10 + 0.75 * front * front
            }
            func glowAlpha(_ level: Int) -> Double {
                bandAlpha(level) * 0.6 * GlobeEdge.smoothstep(0.45, 0.8, bandFront(level))
            }
            if (0..<bands).contains(where: { !glow[$0].isEmpty && glowAlpha($0) > 0.01 }) {
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 5))
                    for level in 0..<bands where !glow[level].isEmpty && glowAlpha(level) > 0.01 {
                        layer.stroke(glow[level], with: .color(accent.opacity(glowAlpha(level))), lineWidth: 3)
                    }
                }
            }
            for level in 0..<bands {
                let a = bandAlpha(level)
                if !faint[level].isEmpty {
                    context.stroke(faint[level], with: .color(ink.thread.opacity(a * 0.45)), lineWidth: 0.8)
                }
                if !strong[level].isEmpty {
                    context.stroke(strong[level], with: .color(ink.thread.opacity(a)), lineWidth: 1.3)
                }
            }
            if !dashed.isEmpty {
                context.stroke(dashed, with: .color(ink.thread.opacity(0.7)),
                               style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round, dash: [5, 4]))
            }
        }
        fill(.hot, accent)

        // Live arcs over the stars and threads, under the faces.
        if !board.lines.isEmpty { arcPainter(project, k: k, zoom: zoom).drawLines(&context) }

        // Faces, back to front: bridges, chain steps and the author.
        var drawn: [(key: String, p: Projected, tint: Color, size: Double, dim: Bool)] = []
        // A filter's matches are the point of the filter, so they never dim.
        let dimLayer = dimLayerFaces && filterTo == nil
        for key in faces {
            guard let p = position(key, project) else { continue }
            if traceTarget == nil, ringFaceSet.contains(key) {
                drawn.append((key, p, ink.ring, 14, false))
            } else if traceTarget == nil, layerFaceSet.contains(key) {
                drawn.append((key, p, ink.haze, 14 - 2 * layerDim, dimLayer))
            } else {
                drawn.append((key, p, accent, 15, false))
            }
        }
        if traceTarget == nil {
            for key in liveFaces { if let p = position(key, project) { drawn.append((key, p, ink.ring, 14, false)) } }
        }
        if let authorP { drawn.append((author, authorP, ink.author, 24, false)) }
        if !live.isEmpty {
            // Live: their ring's colour, and never one of the small dim faces.
            for i in drawn.indices {
                guard let ring = live[drawn[i].key] else { continue }
                drawn[i].tint = ring
                drawn[i].size = max(14, drawn[i].size)
                drawn[i].dim = false
            }
        }
        // Faces the picked layer hides take no seat, so the lit ones get the room.
        drawn = drawn.filter { face in index[face.key].map { alpha[$0] * weight($0) > 0.02 } ?? true }
        drawn.sort { $0.p.depth < $1.p.depth }

        // Seats: a face only where it covers no other face and not the core;
        // the rest stay stars until the globe turns them some room. Dim faces
        // are seated last and hold no seat, so they never push out a bright one.
        let front = drawn.reversed().filter { $0.p.depth >= GlobeEdge.faceGone || $0.key == author }
        let spots = (front.filter { !$0.dim } + front.filter(\.dim)).map {
            TrustMap.FaceSpot(key: $0.key, x: $0.p.point.x, y: $0.p.point.y,
                              r: $0.size * k * $0.p.scale * min(zoom, 1.8))
        }
        let dimKeys = Set(drawn.filter(\.dim).map(\.key))
        let seats = TrustMap.seatFaces(spots, always: live.isEmpty ? [author] : Set(live.keys).union([author]), kept: seated.subtracting(dimKeys),
                                       blocked: [TrustMap.FaceSpot(key: center, x: core.point.x, y: core.point.y, r: coreR)])
        seated = seats

        // Labels: front-most first, skipping any that would cover one placed.
        // Pictures count as placed too, so a name never runs across a face.
        var placed = [CGRect(x: core.point.x - 40, y: core.point.y - coreR, width: 80, height: coreR * 2 + 22)]
            + spots.filter { seats.contains($0.key) }.map { CGRect(x: $0.x - $0.r, y: $0.y - $0.r, width: 2 * $0.r, height: 2 * $0.r) }
        var showLabel = Set<String>()
        let labelCap = zoom < 1.5 ? 9 : 40
        for face in drawn.reversed() where showsNames && face.p.depth > 0.15 && !face.dim && seats.contains(face.key) && showLabel.count < labelCap {
            let r = face.size * k * face.p.scale * min(zoom, 1.8)
            let box = CGRect(x: face.p.point.x - 46, y: face.p.point.y + r + 2, width: 92, height: 16)
            if face.key == author || !placed.contains(where: { $0.intersects(box) }) {
                placed.append(box)
                showLabel.insert(face.key)
            }
        }
        // A seat comes and goes over a quarter second, so a face that loses
        // its room cross-fades with the star it becomes instead of popping.
        var fades = [String: Double](minimumCapacity: drawn.count)
        for face in drawn {
            let seated = seats.contains(face.key)
            // Someone who just went live fades in; the rest open as they are.
            let from = seatFade[face.key] ?? (seated && live[face.key] == nil ? 1 : 0)
            fades[face.key] = GlobeEdge.seat(from, seated: seated,
                                             dt: lastDt, reduceMotion: reduceMotion)
        }
        facesFading = drawn.contains { fades[$0.key] != (seats.contains($0.key) ? 1 : 0) }
        seatFade = fades
        for face in drawn {
            let a = min(1, alpha[index[face.key] ?? centerIndex] * weight(index[face.key] ?? centerIndex))
            let faint = layerFaceSet.contains(face.key) && traceTarget == nil && live[face.key] == nil ? 1 - (1 - Self.dimFace) * layerDim : 1
            let dim = (0.35 + 0.65 * face.p.front) * a * faint
            // Rolling toward the rim the face fades and shrinks into the
            // ember it is round the back; losing its seat, into a star.
            let edge = face.key == author ? 1 : GlobeEdge.face(depth: face.p.depth)
            let shown = edge * (fades[face.key] ?? 0)
            if shown < 0.99 {
                let e = (3.2 + 0.4 * edge) * face.p.scale * zoom
                context.fill(Path(ellipseIn: CGRect(x: face.p.point.x - e, y: face.p.point.y - e, width: 2 * e, height: 2 * e)),
                             with: .color(face.tint.opacity(dim * (1 - shown))))
            }
            guard shown > 0.01 else { continue }
            let r = GlobeEdge.faceRadius(face.size * k * face.p.scale * min(zoom, 1.8), shown: shown)
            drawFace(&context, key: face.key, at: face.p.point, r: r, tint: face.tint, opacity: dim * shown, name: name)
            if showLabel.contains(face.key) {
                let text = context.resolve(Text(name(face.key))
                    .font(.system(size: face.key == author ? 14 : 11, weight: .semibold))
                    .foregroundColor(ink.label.opacity(0.9 * dim * shown * GlobeEdge.smoothstep(0.15, 0.35, face.p.depth))))
                context.draw(text, at: CGPoint(x: face.p.point.x, y: face.p.point.y + r + 10))
            }
        }

        if !arcKeys.isEmpty {
            arcPainter(project, k: k, zoom: zoom).drawFaces(&context, seated: seats, pictured: arcKeys) { c, key, p, r, tint, opacity in
                drawFace(&c, key: key, at: p, r: r, tint: tint, opacity: opacity, name: name)
            }
        }

        // Names on plain stars once zoomed well in, where they fit.
        if namesOut {
            for star in labelled where placed.count < 60 {
                let box = CGRect(x: star.at.x - 40, y: star.at.y + star.r + 2, width: 80, height: 13)
                guard !placed.contains(where: { $0.intersects(box) }) else { continue }
                placed.append(box)
                let text = context.resolve(Text(name(star.key)).font(.system(size: 10))
                    .foregroundColor(ink.label.opacity(0.6 * star.a)))
                context.draw(text, at: CGPoint(x: star.at.x, y: star.at.y + star.r + 8))
            }
        }

        // The core last: it is always in front of its own shell.
        drawFace(&context, key: center, at: core.point, r: coreR, tint: live[center] ?? (center == me ? accent : ink.star),
                 opacity: 1, name: name)
        let label = context.resolve(Text(name(center)).font(.system(size: 13, weight: .bold)).foregroundColor(ink.label))
        context.draw(label, at: CGPoint(x: core.point.x, y: core.point.y + coreR + 11))
    }

    // MARK: Drawing live arcs

    /// Where someone sits for an arc. A star from your follows sets out from
    /// their own star on the ring. One from Discover or Global sets out from
    /// that feed's shell, in their direction, so the shells tell the feeds
    /// apart. Anyone else (who a note is aimed at) sits on their star, or on
    /// the outer shell when they aren't on the globe.
    private func arcPoint(_ key: String, setsOutFrom ring: GlobeArcs.Ring?) -> SIMD3<Double> {
        if let ring, ring != .following { return TrustMap.direction(of: key) * ring.radius }
        if let i = index[key], alpha[i] > 0.05 { return dirs[i] * radius[i] }
        return TrustMap.direction(of: key) * TrustMap.outerRadius
    }

    private func arcPainter(_ project: Projector, k: Double, zoom: Double) -> LiveArcsPainter {
        LiveArcsPainter(board: board, now: now, reduceMotion: reduceMotion, center: center, k: k, zoom: zoom,
                        facing: project.facing, project: { project($0) }, place: arcPoint, ink: ink)
    }

    private func drawFace(_ context: inout GraphicsContext, key: String, at p: CGPoint, r: Double,
                          tint: Color, opacity: Double, name: (String) -> String) {
        var c = context
        c.opacity = opacity
        let rect = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        let isLive = live[key] != nil
        // A live ring is plain: no glow.
        if !isLive {
            c.fill(Path(ellipseIn: rect.insetBy(dx: -r * 0.9, dy: -r * 0.9)),
                   with: .radialGradient(Gradient(colors: [tint.opacity(0.35), .clear]),
                                         center: p, startRadius: r * 0.6, endRadius: r * 1.9))
        }
        if let picture = c.resolveSymbol(id: key) {
            c.draw(picture, in: rect)
        } else {
            // No picture yet: a colour of their own and their first initial.
            let hue = index[key].map { (dirs[$0].x + 1) / 2 } ?? 0
            c.fill(Path(ellipseIn: rect), with: .color(Color(hue: hue, saturation: 0.45, brightness: 0.62)))
            let initial = c.resolve(Text(String(name(key).prefix(1)))
                .font(.system(size: r * 0.95, weight: .bold, design: .rounded)).foregroundColor(.white))
            c.draw(initial, at: p)
        }
        c.stroke(Path(ellipseIn: rect), with: .color(tint),
                 lineWidth: isLive ? WotLiveLens.ringWidth(face: r) : max(1.2, r * 0.12))
    }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

