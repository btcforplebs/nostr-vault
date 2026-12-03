import SwiftUI

extension Notification.Name {
    /// A level picked from the WoT tab's swipe-up menu (`WOTDockRoute`).
    static let havenOpenWOTLayer = Notification.Name("com.haven.openWOTLayer")
}

/// Between the WoT tab's swipe-up menu and the tab's globe: the globe says
/// which levels it offers and which one shows; the menu leaves the level
/// picked here until the globe takes it (the tab may not be built yet).
@MainActor
final class WOTDockRoute {
    static let shared = WOTDockRoute()

    /// The level the WoT tab's globe shows.
    private(set) var current: TrustMap.Layer = .everyone
    /// The globe has vouches, so Hop 2 is offered.
    private(set) var hasVouches = false
    private var pending: TrustMap.Layer?

    /// The menu's rows: the levels the globe would offer now.
    var layers: [TrustMap.Layer] {
        let outer = TrustMapOuterWatch.shared.outer
        let unlocked = Set(TrustMap.Layer.allCases.compactMap(\.hop).filter(outer.unlocks(hop:)))
        return WOTDockMenu.layers(hasVouches: hasVouches, unlockedHops: unlocked)
    }

    func globeShows(_ layer: TrustMap.Layer, hasVouches: Bool) {
        current = layer
        self.hasVouches = hasVouches
    }

    func open(_ layer: TrustMap.Layer) {
        pending = layer
        NotificationCenter.default.post(name: .havenOpenWOTLayer, object: nil)
    }

    func take() -> TrustMap.Layer? {
        defer { pending = nil }
        return pending
    }
}

extension TrustWebView {
    /// The WoT tab's globe answers its swipe-up menu: tells it what shows,
    /// and takes a level picked there (on arrival, or while already open).
    func takeDockLayer() {
        guard isWOTTab, let picked = WOTDockRoute.shared.take() else { return }
        searchOpen = false
        closeCard()
        pickLayer(picked)
    }

    func reportDockLayer() {
        guard isWOTTab else { return }
        WOTDockRoute.shared.globeShows(layer, hasVouches: vouches != nil)
    }
}
