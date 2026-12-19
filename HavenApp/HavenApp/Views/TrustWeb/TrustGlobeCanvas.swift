import SwiftUI
import simd
#if canImport(UIKit)
import UIKit
#endif

/// The globe itself: one Canvas, with a frame clock that runs only while
/// something on it moves. Real pictures are Canvas symbols, so a frame never
/// lays out a view.
struct TrustGlobeCanvas: View {
    let frame: TrustWebView.Frame?
    let center: String
    let me: String
    let author: String
    let myFollows: Set<String>
    let haze: [String]
    /// The part of the haze at least `TrustMap.closeVouches` of your follows follow.
    var closeHaze: Set<String> = []
    /// Follows drawn as faces when the core is the person everyone is
    /// measured against (your own globe on the WOT tab).
    let ringFaces: [String]
    /// Pictures on the outer shell for the picked layer (Close or Further
    /// out), on your own globe.
    var layerFaces: [String] = []
    /// Who the filter icons leave lit; nil when none is on.
    var filterLit: Set<String>? = nil
    /// False while a sheet covers the globe: the clock stops.
    let running: Bool
    /// Which part of the web is lit (the WOT tab's layer picker). A hop
    /// zooms out to its outer ring (`GlobeRingZoom`).
    var layer: TrustMap.Layer = .everyone
    let summary: String
    let avatar: (String, CGFloat) -> AnyView
    let name: (String) -> String
    /// Whether someone's picture is known: a hop sphere seats only those as
    /// faces, so it never fills with lettered stand-ins.
    var hasPicture: (String) -> Bool = { _ in true }
    let onTap: (String) -> Void
    /// The person the trust card is about: the globe turns to face them.
    var focus: String? = nil
    /// The people you follow who follow `focus`: its threads run through them.
    var focusBridges: [String] = []
    /// A tap that lands on no one, e.g. to close the trust card.
    var onEmptyTap: () -> Void = {}
    /// The WOT tab's globe, where the bar's Live arrivals switch draws notes
    /// arriving at the relay. A post's globe never does.
    var liveArcs = false
    /// The WOT tab's globe: it keeps drifting while on screen. A post's
    /// globe drifts a while after a touch, then sleeps.
    var keepsDrifting = false
    /// Names under the faces; off on the WOT tab.
    var showsNames = true
    /// Your own globe on the WOT tab: the rings past your circle
    /// (`GlobeOuterRings`).
    var showsOuterRings = false

    /// The globe shows about this many times `TrustMap`'s face counts: more
    /// pictures overall, not quite double (Logen, 10/14).
    nonisolated static let faceScale = 1.8
    nonisolated static func faces(_ count: Int) -> Int { Int((Double(count) * faceScale).rounded()) }
    /// Bridges drawn as faces; the rest stay bright stars.
    static let maxFaces = faces(12)
    /// Spinning and turning to a person both take about this long; a new
    /// person's globe settles in after it.
    private static let turnDelay: Duration = .milliseconds(380)

    @StateObject private var scene = GlobeScene()
    @StateObject private var arrivals = GlobeArrivalStream()
    @ObservedObject private var outer = TrustMapOuterWatch.shared
    #if DEBUG
    @State private var probe = GlobeStormProbe()
    #endif
    @AppStorage(LiveArcsSetting.key) private var liveArcsOn = LiveArcsSetting.defaultOn
    @AppStorage(LiveArcsSetting.friendsKey) private var friendsOn = true
    @AppStorage(LiveArcsSetting.extrasKey) private var extrasOn = true
    /// The Live lens (`WotLiveLens`), from the WOT bar's ⋯ menu.
    @AppStorage(WotLiveLens.key) private var liveLens = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.globeDay) private var day
    @State private var appIsActive = true
    /// Off when the tab or the post leaves the screen: a drifting globe's
    /// clock never runs behind another tab.
    @State private var onScreen = false
    @State private var lastDrag: CGSize = .zero
    @State private var pinchBase: CGFloat = 1
    /// The picked hop sphere's people facing you, or coming round
    /// (`GlobeHopSphere.windowIfChanged`): their pictures are symbols.
    @State private var sphereWindow: [String] = []
    /// The trust card's person when they are on a hop sphere: their path in
    /// to you (`GlobeChain`), and when it started drawing in.
    @State private var sphereChain: [GlobeChain.Link] = []
    @State private var sphereChainBorn: TimeInterval = 0
    /// Reset by SwiftUI when a gesture ends *or is cancelled*; `onEnded` is
    /// skipped on cancel, so this is what puts the camera back to rest.
    @GestureState private var dragActive = false
    @GestureState private var pinchActive = false

    private struct LoadKey: Hashable {
        let center: String
        let ring: Int
        let bridges: Int
        let chains: Int
        let haze: Int
        let close: Int
        let mine: Int
        /// Who is in the ring, not just how many: a follow and an unfollow
        /// together keep the count.
        let ringHash: Int
        /// Who is in the haze: past its cap, a newcomer swaps in for someone
        /// at the margin and the count stays put.
        let hazeHash: Int
        let faces: [String]
        let layerFaces: [String]
    }

    private var loadKey: LoadKey? {
        frame.map {
            LoadKey(center: $0.center, ring: $0.ring.count, bridges: $0.bridges.count,
                    chains: $0.chains?.count ?? -1, haze: haze.count, close: closeHaze.count, mine: myFollows.count,
                    ringHash: $0.ring.hashValue, hazeHash: haze.hashValue, faces: ringFaces,
                    layerFaces: layerFaces)
        }
    }

    var body: some View {
        GeometryReader { geo in
            // Full rate only under a finger (a drag, its flick, a pinch). A
            // storm of arrivals at 60 fps; drift, settling and a few arcs at 30.
            // The idle globe was the heat, then a storm at 120 (10/20).
            TimelineView(.animation(minimumInterval: pinchActive ? nil : scene.frameRate.perSecond.map { 1 / $0 },
                                    paused: !scene.awake || !clockAllowed)) { timeline in
                Canvas { context, size in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    scene.ink = day ? .day : .night
                    // Ticked before anything is drawn, so a hop sphere turns
                    // with this frame's camera, the same as the inner globe.
                    #if DEBUG
                    probe.frame(at: now, lines: { scene.arcsInFlight }) {
                        scene.tick(now: now)
                        drawScene(in: &context, size: size)
                    }
                    #else
                    scene.tick(now: now)
                    drawScene(in: &context, size: size)
                    #endif
                } symbols: {
                    ForEach(scene.faceKeys, id: \.self) { key in
                        avatar(key, GlobeScene.pictureSize).tag(key)
                    }
                    ForEach(spherePictures, id: \.self) { key in
                        avatar(key, GlobeScene.pictureSize).tag(key)
                    }
                }
            }
            .overlay {
                if liveArcs && liveLens {
                    WotLiveLensLayer(point: lensPoint, avatar: avatar, me: me, focus: focus)
                }
            }
            #if DEBUG
            .overlay(alignment: .topLeading) {
                if liveArcs && liveArcsOn {
                    GlobeStormReadout(perMinute: arrivals.perMinute, inFlight: scene.arcsInFlight)
                        .padding(8)
                }
            }
            #endif
            .contentShape(Rectangle())
            .gesture(drag(in: geo.size).simultaneously(with: magnify(in: geo.size)))
            .simultaneousGesture(taps(in: geo.size))
            .accessibilityElement()
            .accessibilityLabel(Text("Web of Trust globe"))
            .accessibilityValue(Text(summary))
            .accessibilityHint(Text("Swipe up or down to zoom. Actions go to a person."))
            .accessibilityAdjustableAction { direction in
                let range = GlobeCamera.zoomRange
                let step = direction == .increment ? 0.3 : -0.3
                scene.camera.zoomTarget = min(range.upperBound, max(range.lowerBound, scene.camera.zoomTarget + step))
                scene.camera.touch(at: Date.timeIntervalSinceReferenceDate)
                scene.wake()
            }
            .accessibilityActions {
                ForEach(scene.faceKeys.filter { $0 != center }, id: \.self) { key in
                    Button("Go to \(name(key))") { onTap(key) }
                }
                Button("Reset view") { scene.reset() }
            }
        }
        .onAppear {
            onScreen = true
            scene.camera.keepsDrifting = keepsDrifting
            LiveArcsSetting.retireCutSwitches()
            scene.showsNames = showsNames
            scene.reduceMotion = reduceMotion
            scene.focus(layer, zoomsToRings: showsOuterRings)
            scene.filter(filterLit)
        }
        .onDisappear { onScreen = false }
        .onChange(of: layer) { _, layer in scene.focus(layer, zoomsToRings: showsOuterRings) }
        .task(id: liveArcs && liveArcsOn && clockAllowed ? show : nil) {
            // Listens while the switch is on, the globe is on screen and
            // uncovered, and the app is in front; leaving the tab or the app,
            // or a sheet over the globe, cancels this and closes the
            // connections (arrivals were dropped there anyway), and coming
            // back starts it again, asking from then: what arrived meanwhile
            // never flies as a burst (Android stops on pause too).
            guard liveArcs && liveArcsOn && clockAllowed else { return }
            scene.setLiveArcs(true)
            let token = arrivals.start(me: me, show: show)
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            // A quick off and on can start the next run before this one ends.
            if arrivals.stop(token) { scene.setLiveArcs(false) }
        }
        // While the clock is stopped nothing would move them on: they're
        // dropped rather than piling up behind a sheet or another app.
        .onReceive(arrivals.arrived) { arrival in
            if clockAllowed { scene.arrive(arrival) }
        }
        // The Live lens asks only while it is on and the globe is uncovered.
        .task(id: liveArcs && liveLens && clockAllowed) {
            guard liveArcs && liveLens && clockAllowed else { return }
            await WotLiveLensService.shared.run(wot: lensWeb)
        }
        .onChange(of: liveLens) { _, on in if !on { WotLiveLensService.shared.stop() } }
        .onChange(of: filterLit) { _, lit in scene.filter(lit) }
        .onChange(of: outer.outer) { _, _ in if showsOuterRings { scene.wake() } }
        .onChange(of: focus) { _, key in
            let onSphere = showsOuterRings ? key.flatMap(GlobeHopSphere.direction(of:)) : nil
            if let key { scene.turn(to: key, on: onSphere) }
            // Someone on a hop sphere: their path runs in through the layers
            // (`GlobeChainPainter`), not the inner globe's own threads.
            sphereChain = onSphere == nil ? [] : key.map {
                GlobeChain.links(from: $0, copy: DiscoveryReachStore.shared.copy, follows: myFollows)
            } ?? []
            sphereChainBorn = Date.timeIntervalSinceReferenceDate
            // The Live lens draws no threads.
            let lens = liveArcs && liveLens
            scene.trace(to: sphereChain.isEmpty && !lens ? key : nil, through: sphereChain.isEmpty && !lens ? focusBridges : [])
        }
        .onChange(of: focusBridges) { _, bridges in
            if sphereChain.isEmpty, !(liveArcs && liveLens) { scene.trace(to: focus, through: bridges) }
        }
        .onChange(of: reduceMotion) { _, reduced in
            scene.reduceMotion = reduced
            if reduced { scene.camera.spin = .zero }
            scene.wake()
        }
        .onChange(of: center) { _, key in scene.turn(to: key) }
        .onChange(of: dragActive) { _, active in
            guard !active else { return }
            scene.camera.dragging = false
            lastDrag = .zero
            scene.wake()
        }
        .onChange(of: pinchActive) { _, active in
            if !active { pinchBase = 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.didBecomeActive)) { _ in appIsActive = true }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.willResignActive)) { _ in appIsActive = false }
        .task(id: loadKey) {
            guard let frame else { return }
            // Turn to the new person first, then let the globe re-settle around them.
            if scene.hasLoaded, frame.center != scene.center, !reduceMotion {
                try? await Task.sleep(for: Self.turnDelay)
                guard !Task.isCancelled else { return }
            }
            scene.load(frame, me: me, author: author, myFollows: myFollows, haze: haze, closeHaze: closeHaze,
                       ringFaces: ringFaces, layerFaces: layerFaces, layer: layer)
        }
    }

    /// The flat rings behind the globe, the globe, then a picked hop's
    /// sphere over it (`GlobeOuterRings.drawSpheres`).
    private func drawScene(in context: inout GraphicsContext, size: CGSize) {
        guard showsOuterRings else {
            return scene.draw(in: &context, size: size, accent: .orange, name: name)
        }
        let zoom = scene.camera.zoom, level = scene.ringZoom
        GlobeOuterRings.draw(outer.outer, in: &context, size: size, zoom: zoom,
                             phone: GlobeScene.isPhone, ink: scene.ink, level: level)
        scene.draw(in: &context, size: size, accent: .orange, name: name)
        GlobeOuterRings.drawSpheres(outer.outer, in: &context, size: size, zoom: zoom, phone: GlobeScene.isPhone,
                                    ink: scene.ink, level: level, turn: simd_double3x3(scene.camera.orientation),
                                    pole: GlobeSphereField.pole(center: center), pictures: Set(sphereFaces), focus: focus)
        drawChain(in: &context, size: size)
        if let window = GlobeHopSphere.windowIfChanged(now: Date.timeIntervalSinceReferenceDate) {
            // Not from inside the draw: the symbols publish on the next turn.
            DispatchQueue.main.async { sphereWindow = window }
        }
    }

    /// The card's hop-sphere person's path to you, through each link's spot
    /// as drawn this frame, ending at the core.
    private func drawChain(in context: inout GraphicsContext, size: CGSize) {
        guard !sphereChain.isEmpty, focus == sphereChain.first?.key else { return }
        let found = sphereChain.map { link -> (point: CGPoint, front: Double)? in
            if let hop = link.hop, hop >= TrustMapOuter.firstHop {
                return GlobeHopSphere.screenPoint(of: link.key, hop: hop)
            }
            return scene.screenPoint(of: link.key, in: size) ?? GlobeHopSphere.screenPoint(of: link.key, hop: nil)
        }
        guard let core = scene.screenPoint(of: nil, in: size) else { return }
        var (points, startsAtTapped) = GlobeChain.path(found)
        points.append(core)
        let t = (Date.timeIntervalSinceReferenceDate - sphereChainBorn) / GlobeChainPainter.drawIn
        GlobeChainPainter.draw(points, progress: min(1, t), ringsStart: startsAtTapped,
                               in: &context, accent: .orange, ink: scene.ink)
    }

    /// Who on the picked hop's sphere may show a face: those facing you or
    /// coming round whose picture is in.
    private var sphereFaces: [String] {
        guard showsOuterRings, layer.hop != nil else { return [] }
        return sphereWindow.filter(hasPicture)
    }

    /// Their symbols, less any the globe already registers (a tag must be
    /// unique; a traced person is drawn from the globe's own symbol).
    private var spherePictures: [String] {
        let taken = Set(scene.faceKeys)
        return sphereFaces.filter { !taken.contains($0) }
    }

    /// Where the Live lens draws `key` (the core when nil): the inner globe,
    /// else the picked hop's sphere.
    private func lensPoint(_ key: String?, _ size: CGSize) -> CGPoint? {
        if let p = scene.screenPoint(of: key, in: size)?.point { return p }
        guard showsOuterRings, let key else { return nil }
        return GlobeHopSphere.screenPoint(of: key, hop: nil)?.point
    }

    /// Everyone on your web, at every hop, for the Live lens to match.
    private var lensWeb: Set<String> {
        var web = Set([me]).union(myFollows).union(haze).union(ringFaces).union(layerFaces)
        if let frame { web.formUnion(frame.ring); web.formUnion(frame.bridges) }
        if let people = DiscoveryReachStore.shared.copy?.people.keys { web.formUnion(people) }
        return web
    }

    /// False while a sheet or another app covers the globe: the clock stops.
    private var clockAllowed: Bool { onScreen && running && appIsActive }

    /// The My Web switches beside Live stars; a change reopens the live REQ.
    private var show: GlobeArcs.Show { GlobeArcs.Show(friends: friendsOn, extras: extrasOn) }

    /// Turns the globe under the finger.
    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($dragActive) { _, active, _ in active = true }
            .onChanged { value in
                let now = Date.timeIntervalSinceReferenceDate
                let dx = value.translation.width - lastDrag.width, dy = value.translation.height - lastDrag.height
                scene.camera.dragging = true
                scene.camera.drag(dx: dx, dy: dy, at: now)
                lastDrag = value.translation
                scene.wake()
            }
            .onEnded { value in
                scene.camera.dragging = false
                lastDrag = .zero
                let now = Date.timeIntervalSinceReferenceDate
                // A flick spins the globe.
                scene.camera.flick(vx: value.velocity.width, vy: value.velocity.height,
                                   at: now, reduceMotion: reduceMotion)
                scene.wake()
            }
    }

    /// Zooms the globe's camera.
    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinchActive) { _, active, _ in active = true }
            .onChanged { value in
                let range = GlobeCamera.zoomRange
                let zoom = scene.camera.zoomTarget * Double(value.magnification / pinchBase)
                scene.camera.zoomTarget = min(range.upperBound, max(range.lowerBound, zoom))
                scene.camera.touch(at: Date.timeIntervalSinceReferenceDate)
                pinchBase = value.magnification
                scene.wake()
            }
            .onEnded { _ in pinchBase = 1 }
    }

    /// A double-tap resets; a single tap waits until it can't be one, so a
    /// double-tap on a face doesn't also fly there.
    private func taps(in size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { _ in scene.reset() }
            .exclusively(before: SpatialTapGesture().onEnded { tap in
                // A hop's sphere is in front, except over the inner globe
                // nested in its middle: there the globe's own faces come first.
                let key: String?
                if liveArcs && liveLens {
                    // The Live lens only answers live people.
                    key = WotLiveLensService.shared.sessions.flatMap(\.members).first { member in
                        guard let p = lensPoint(member, size) else { return false }
                        return hypot(p.x - tap.location.x, p.y - tap.location.y) < 32
                    }
                } else if showsOuterRings, GlobeHopSphere.inHole(tap.location) {
                    key = scene.hit(tap.location, in: size) ?? GlobeHopSphere.hit(tap.location)
                } else {
                    key = (showsOuterRings ? GlobeHopSphere.hit(tap.location) : nil) ?? scene.hit(tap.location, in: size)
                }
                guard let key else { return onEmptyTap() }
                #if os(iOS)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
                onTap(key)
            })
    }
}
