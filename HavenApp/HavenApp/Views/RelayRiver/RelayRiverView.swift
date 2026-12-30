import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Your relays as a river, the Web of Trust's sister: notes come in at the
/// top, pass your devices with your group relays on both sides, and your posts go
/// out at the bottom. Each dot in a stream is someone you follow; the bright
/// ones that move are real notes arriving. A card's buttons are `act`'s to do:
/// the river itself changes nothing.
///
/// Full bleed inside `RelaysTabView`, which keeps the card clear of the dock
/// and of My Relays.
struct RelayRiverView: View {
    let act: (RiverAction, RiverSpot) -> Void
    @StateObject private var model = RelayRiverModel()
    @StateObject private var scene = RiverScene()
    @ObservedObject private var power = PowerSaveMode.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picked: RiverPick?
    /// VoiceOver goes to the card its action opened.
    @AccessibilityFocusState private var onCard: Bool
    /// Moves the card in and out.
    @State private var stage = MotionStage()
    @State private var onScreen = false
    @State private var appIsActive = true
    @State private var drag: (center: CGPoint, place: RiverPlace)?
    @State private var pinch: (zoom: CGFloat, point: CGPoint)?
    /// Reset when a gesture ends or is cancelled, which `onEnded` misses.
    @GestureState private var dragging = false
    @GestureState private var pinching = false

    /// False behind another tab, a sheet's app switch or the lock screen.
    private var running: Bool { onScreen && appIsActive }

    var body: some View {
        GeometryReader { geo in
            let full = CGSize(width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                              height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
            #if os(macOS)
            let topBar = geo.safeAreaInsets.top + 60
            #else
            let topBar = geo.safeAreaInsets.top
            #endif
            river(full, topBar: topBar)
                .ignoresSafeArea()
                .overlay(alignment: .bottom) { card }
                #if os(macOS)
                .overlay(alignment: .topLeading) { placeMenu.applyGlassCapsule().padding(16) }
                #endif
        }
        .background(GlobeSpace())
        // Dark in every mode, like the globe.
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                ChromeMorphCapsule(alignment: .leading, isEnabled: false) { placeMenu }
            }
            .hidingSharedToolbarBackground()
        }
        #else
        .navigationTitle("Relays")
        #endif
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.didBecomeActive)) { _ in appIsActive = true }
        .onReceive(NotificationCenter.default.publisher(for: AppActivity.willResignActive)) { _ in appIsActive = false }
        .onChange(of: running, initial: true) { _, running in
            if running {
                scene.reduceMotion = reduceMotion
                scene.drifts = PowerSaveRule.globeDrifts(saving: power.isOn)
                model.traffic.onArrival = { [weak scene, weak model] in
                    // Under Reduce Motion nothing flies, so nothing is kept.
                    if let scene, let model { scene.arrive(model.traffic.take()) }
                }
                model.start()
                scene.touch()
            } else {
                model.stop()
                scene.dropNotes()
            }
        }
        .onChange(of: reduceMotion) { _, reduced in
            scene.reduceMotion = reduced
            if reduced { scene.dropNotes() }
            scene.touch()
        }
        .onChange(of: power.isOn) { _, saving in
            scene.drifts = PowerSaveRule.globeDrifts(saving: saving)
            scene.touch()
        }
    }

    // MARK: River

    private func river(_ size: CGSize, topBar: CGFloat) -> some View {
        // Full rate only under a finger or on the way somewhere, as the globe.
        let quick = dragging || pinching
        return MotionClock(perSecond: quick ? nil : 30, paused: !scene.awake || !running) { date in
            Canvas { context, size in
                let now = date.timeIntervalSinceReferenceDate
                scene.tick(now: now, in: size)
                RiverPainter(map: scene.map, layout: scene.layout, camera: scene.camera, flights: scene.flights, now: now,
                             current: scene.current, size: size, picked: picked, openness: scene.openness,
                             topBar: topBar).draw(in: &context)
            }
        }
        .contentShape(Rectangle())
        .gesture(pan(in: size).simultaneously(with: magnify(in: size)))
        .simultaneousGesture(taps(in: size))
        .onChange(of: model.map, initial: true) { _, map in scene.load(map, width: RiverLayout.worldWidth(for: size)) }
        .onChange(of: size) { _, size in scene.load(model.map, width: RiverLayout.worldWidth(for: size)) }
        .accessibilityElement()
        .accessibilityLabel(Text("Relay river"))
        .accessibilityValue(Text(model.loaded ? model.map.summary : "Loading"))
        .accessibilityHint(Text("Actions go to each part and to your relays, devices and group relays."))
        .accessibilityActions {
            ForEach(places, id: \.self) { place in
                Button(place.menuTitle) { go(place, in: size) }
            }
            Button(scene.isOpen ? "Close \(RiverMap.middle)" : "Open \(RiverMap.middle)") { toggleMiddle(in: size) }
            ForEach(model.map.devices) { device in
                Button("\(device.name), \(device.status)") { scene.open(in: size); pick(.device(device.id)) }
            }
            ForEach(model.map.groupRelays.prefix(20)) { relay in Button(relay.name) { pick(.groupRelay(relay.id)) } }
            ForEach(model.map.sources.filter(\.mine)) { source in Button("Relay \(source.name)") { pick(.source(source.id)) } }
            ForEach(model.map.sources.filter { !$0.mine }.prefix(20)) { source in
                Button("People you follow use \(source.name)") { pick(.source(source.id)) }
            }
            ForEach(model.map.outlets) { outlet in Button("Posting to \(outlet.name)") { pick(.outlet(outlet.id)) } }
        }
        .background { sizeKeeper(size) }
    }

    /// The picker sits outside the canvas and needs its size to aim.
    @State private var size: CGSize = .zero
    private func sizeKeeper(_ now: CGSize) -> some View {
        Color.clear.onChange(of: now, initial: true) { _, now in size = now }
    }

    // MARK: Chrome

    private var places: [RiverPlace] { RiverPlace.allCases.filter { $0.shows(model.map) } }

    private var placeMenu: some View {
        RiverMenu(places: places, place: scene.place) { go($0, in: size) }.equatable()
    }

    @ViewBuilder private var card: some View {
        if let picked, let card = RiverCard(picked, in: model.map, act: act, openGroup: { GroupChatRoute.show($0) }, close: { pick(nil) }) {
            card.padding(.horizontal, 16).padding(.bottom, 12)
                .accessibilityElement(children: .contain)
                .accessibilityFocused($onCard)
                .transition(Motion.cardRise)
        }
    }

    private func pick(_ pick: RiverPick?) {
        stage.move { picked = pick }
        if pick != nil { DispatchQueue.main.async { onCard = true } }
        scene.touch()
    }

    private func go(_ place: RiverPlace, in size: CGSize) {
        pick(nil)
        if place == .devices { scene.open(in: size) } else { scene.fly(to: place, in: size) }
    }

    private func toggleMiddle(in size: CGSize) {
        go(scene.isOpen ? .all : .devices, in: size)
    }

    // MARK: Gestures

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($dragging) { _, on, _ in on = true }
            .onChanged { value in
                guard pinch == nil else { drag = nil; return }
                let start = drag?.center ?? scene.camera.center, scale = scene.camera.scale(in: size)
                if drag == nil { drag = (start, scene.place); scene.camera.stop() }
                scene.camera.center = CGPoint(x: start.x - value.translation.width / scale, y: start.y - value.translation.height / scale)
                scene.camera.clamp(width: scene.layout.width)
                scene.touch()
            }
            .onEnded { value in
                defer { drag = nil }
                guard let from = drag?.place, let place = swipe(value.predictedEndTranslation, from: from) else { return }
                scene.fly(to: place, in: size)
            }
    }

    /// A real swipe rides to the next part of the river; a slow drag only moves.
    private func swipe(_ throwTo: CGSize, from: RiverPlace) -> RiverPlace? {
        let dx = throwTo.width, dy = throwTo.height, order: [RiverPlace]
        if abs(dy) > 280, abs(dy) > abs(dx) * 1.4 {
            order = dy > 0 ? [.goingOut, .devices, .comingIn] : [.comingIn, .devices, .goingOut]
        } else if abs(dx) > 240, abs(dx) > abs(dy) * 1.4 {
            order = dx > 0 ? [.groupsRight, .devices, .groupsLeft] : [.groupsLeft, .devices, .groupsRight]
        } else { return nil }
        // From the whole river, or from the side, the middle counts as here.
        let here = order.firstIndex(of: from) ?? 1
        return order[(here + 1)...].first { $0.shows(model.map) }
    }

    private func magnify(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($pinching) { _, on, _ in on = true }
            .onChanged { value in
                let start = pinch ?? (scene.camera.zoom, scene.camera.world(value.startLocation, in: size))
                if pinch == nil { pinch = start }
                scene.camera.pinch(to: start.zoom * value.magnification, holding: start.point, at: value.startLocation,
                                   in: size, width: scene.layout.width)
                scene.touch()
            }
            .onEnded { _ in pinch = nil }
    }

    /// Double-tap goes in there, or back out from close up; one tap picks.
    private func taps(in size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { tap in
                if scene.camera.heading.zoom > 3 { return go(.all, in: size) }
                scene.camera.fly(to: scene.camera.world(tap.location, in: size), zoom: scene.camera.zoom * 2.2, animated: !reduceMotion)
                scene.touch()
            }
            .exclusively(before: SpatialTapGesture().onEnded { tap in
                let hit = scene.hit(tap.location, in: size)
                #if os(iOS)
                if hit != nil || scene.inShape(tap.location, in: size) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                #endif
                // The middle opens on a tap; a tap beside it closes it again.
                if scene.inShape(tap.location, in: size) {
                    if !scene.isOpen { return go(.devices, in: size) }
                } else if scene.isOpen {
                    scene.fly(to: .all, in: size)
                }
                pick(hit)
            })
    }
}

/// The picker. Redrawn only when its own words change: relays still coming in
/// rebuilt it while it was open, and the tap was lost.
private struct RiverMenu: View, Equatable {
    let places: [RiverPlace]
    let place: RiverPlace
    let go: (RiverPlace) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.places == b.places && a.place == b.place }

    var body: some View {
        Menu {
            ForEach(places, id: \.self) { place in
                Button { go(place) } label: { Label(place.menuTitle, systemImage: place.symbolName) }
            }
        } label: {
            HStack(spacing: 0) {
                Image(systemName: place.symbolName)
                    .font(.appSystem(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                Text(place.title)
                    .font(.appSystem(size: 17, weight: .bold))
                    .padding(.leading, 6)
                Image(systemName: "chevron.down")
                    .font(.appSystem(size: 9, weight: .bold))
                    .padding(.leading, 4)
                    .padding(.trailing, 12)
            }
            .foregroundColor(.white)
            .padding(.leading, 7)
            .padding(.vertical, 7)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Showing: \(place.title)"))
        .accessibilityHint(Text("Pick a part of the river to go to"))
    }
}
