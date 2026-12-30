import Foundation

/// The rows of the Messages and WoT tabs' swipe-up menus (Logen 2026-12-03),
/// as plain data so they can be tested. The dock draws them with
/// `DockHoldMenu`: the first row sits right above the finger, the last one
/// on top. Android twin: none yet (the Moto's dock has no hold menus).
struct DockMenuItem: Equatable {
    let id: String
    let title: String
    let symbol: String
    var unread = false
    var current = false
    /// A thin line under this row, as drawn.
    var dividerBelow = false
    /// A group relay: its own picture replaces the symbol.
    var isRelay = false
    var picture: URL?
}

// MARK: - Messages

/// Swipe up on Messages: Messages, then your group relays past a line, the
/// most recently active nearest the finger, a red dot on each with something
/// unread. The same relays, order and names as the row on top of Messages
/// (`MessagesRelays`).
enum MessagesDockMenu {
    static let inboxID = "inbox"
    static let relayPrefix = "relay:"

    struct RelayRow: Equatable {
        let url: String
        let name: String
        var icon: URL?
        let unread: Bool
    }

    /// What Messages is asked to show: a menu row, or a chat from a link,
    /// a notification or a group's page.
    enum Pick: Equatable {
        case inbox
        case relay(String)
        case group(GroupRef)
    }

    /// `showing` is what Messages is on when it is the tab you are on, nil
    /// otherwise.
    ///
    /// `maxRows` is how many rows fit on screen. With more relays than fit,
    /// the unread ones are kept first, then the rest, all in their order, and
    /// the Messages row carries the dot of any left out: its screen has them all.
    static func items(directUnread: Bool, relays: [RelayRow], showing: Pick?, maxRows: Int = .max) -> [DockMenuItem] {
        let shown = fitting(relays, room: maxRows - 1)
        let leftOut = shown.count < relays.count
            && relays.contains { r in r.unread && !shown.contains { $0.url == r.url } }
        return [DockMenuItem(id: inboxID, title: "Messages", symbol: "bubble.left.and.bubble.right",
                             unread: directUnread || leftOut, current: showing == .inbox)]
            + shown.enumerated().map { i, relay in
                DockMenuItem(id: relayPrefix + relay.url, title: relay.name, symbol: "server.rack",
                             unread: relay.unread, current: showing == .relay(relay.url),
                             dividerBelow: i == 0, isRelay: true, picture: relay.icon)
            }
    }

    static func fitting(_ relays: [RelayRow], room: Int) -> [RelayRow] {
        guard relays.count > room else { return relays }
        let unread = relays.indices.filter { relays[$0].unread }
        let read = relays.indices.filter { !relays[$0].unread }
        let kept = Set((unread + read).prefix(max(0, room)))
        return relays.indices.filter(kept.contains).map { relays[$0] }
    }

    /// The row's id back to what it opens; nil for a relay that has left
    /// the list since the menu opened.
    static func pick(_ id: String, relays: [String]) -> Pick? {
        if id == inboxID { return .inbox }
        guard id.hasPrefix(relayPrefix) else { return nil }
        let url = String(id.dropFirst(relayPrefix.count))
        return relays.contains(url) ? .relay(url) : nil
    }
}

// MARK: - WoT

/// Swipe up on WoT: the web's levels as the globe's top-left menu lists them
/// (Everyone, Following, Hop 2 when vouches are in, and each unlocked hop),
/// then Search on top, past a line.
enum WOTDockMenu {
    static let searchID = "search"
    static let layerPrefix = "layer:"

    enum Pick: Equatable {
        case layer(TrustMap.Layer)
        case search
    }

    /// The levels the globe offers: greyed hops are left out (the globe's
    /// own menu says what unlocks them).
    static func layers(hasVouches: Bool, unlockedHops: Set<Int>) -> [TrustMap.Layer] {
        TrustMap.layers(hasVouches: hasVouches).filter { layer in
            layer.hop.map(unlockedHops.contains) ?? true
        }
    }

    static func items(layers: [TrustMap.Layer], current: TrustMap.Layer?) -> [DockMenuItem] {
        var rows = layers.map {
            DockMenuItem(id: layerPrefix + $0.rawValue, title: $0.title, symbol: $0.symbolName,
                         current: $0 == current)
        }
        rows.append(DockMenuItem(id: searchID, title: "Search", symbol: "magnifyingglass", dividerBelow: true))
        return rows
    }

    static func pick(_ id: String) -> Pick? {
        if id == searchID { return .search }
        guard id.hasPrefix(layerPrefix) else { return nil }
        return TrustMap.Layer(rawValue: String(id.dropFirst(layerPrefix.count))).map(Pick.layer)
    }
}

// MARK: - Placement

/// Where a thumb-centered dock menu sits across the screen (Messages and WoT,
/// Logen 2026-12-06): its middle on the finger's x when it opens, slid back
/// in so it keeps `margin` from both screen edges. A menu wider than the
/// screen less its margins sits in the middle. Android and web match this
/// with the same numbers (dp / CSS px).
enum DockMenuPlacement {
    /// Space kept between the menu and either screen edge.
    static let margin: Double = 12

    /// The menu's middle x, in the same coordinates as `fingerX` and the
    /// screen edges.
    static func centerX(fingerX: Double, menuWidth: Double,
                        screenMinX: Double, screenMaxX: Double,
                        margin: Double = DockMenuPlacement.margin) -> Double {
        let half = menuWidth / 2
        let low = screenMinX + margin + half
        let high = screenMaxX - margin - half
        guard low <= high else { return (screenMinX + screenMaxX) / 2 }
        return min(max(fingerX, low), high)
    }
}

// MARK: - Room

/// How many hold-menu rows fit in the room the screen leaves: the rows are
/// 42 pt with 2 pt between them, inside 6 pt of padding, 10 pt clear of the
/// tab and 12 pt clear of the safe area's top. Never fewer than 3.
enum DockMenuRoom {
    static let rowHeight: Double = 44
    static let chrome: Double = 6 * 2 + 10 + 12

    static func rows(room: Double) -> Int {
        max(3, Int(((room - chrome + 2) / rowHeight).rounded(.down)))
    }
}
