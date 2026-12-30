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
    /// Vouches are in, so Hop 2 is offered. Read from the web of trust the
    /// feeds load at launch (the globe reads the same counts), so the menu
    /// has Hop 2 before the globe was ever opened.
    var hasVouches: Bool { FeedService.shared.wotVouches != nil }
    private var pending: TrustMap.Layer?
    private var warming = false

    /// Built with the dock at launch: reads the web's counts now, so the
    /// first hold already knows about vouches.
    private init() { warm() }

    /// The web of trust read off the main thread when the active account's
    /// copy is not loaded yet or changed (an account switch); a no-op otherwise.
    private func warm() {
        guard !warming else { return }
        warming = true
        Task { @MainActor in
            await FeedService.shared.loadWotPubkeysInBackgroundIfChanged()
            warming = false
        }
    }

    /// The menu's rows: the levels the globe would offer now.
    var layers: [TrustMap.Layer] {
        warm()
        let outer = TrustMapOuterWatch.shared.outer
        let unlocked = Set(TrustMap.Layer.allCases.compactMap(\.hop).filter(outer.unlocks(hop:)))
        return WOTDockMenu.layers(hasVouches: hasVouches, unlockedHops: unlocked)
    }

    func globeShows(_ layer: TrustMap.Layer) {
        current = layer
    }

    func open(_ layer: TrustMap.Layer) {
        pending = layer
        WebSideStore.shared.show(.trust)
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
        WOTDockRoute.shared.globeShows(layer)
    }
}
