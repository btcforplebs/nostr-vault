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
}

// MARK: - Messages

/// Swipe up on Messages: DM first, then every joined group by name, a red
/// dot on each with something unread. The same lists, names and dots as the
/// Messages screen's top-left menu (`MessagesPickerMenu`).
enum MessagesDockMenu {
    static let directID = "direct"
    static let groupPrefix = "group:"

    struct GroupRow: Equatable {
        let ref: GroupRef
        let name: String
        let unread: Bool
    }

    enum Pick: Equatable {
        case direct
        case group(GroupRef)
    }

    /// `showing` is the list on screen when Messages is the tab you are on,
    /// nil otherwise; only DM can be marked current (a group opens over the
    /// Groups list, which has no row here).
    static func items(directUnread: Bool, groups: [GroupRow], showing: MessagesTab?) -> [DockMenuItem] {
        var rows = [DockMenuItem(id: directID, title: "DM", symbol: "bubble.left.and.bubble.right",
                                 unread: directUnread, current: showing == .direct)]
        rows += groups.map {
            DockMenuItem(id: groupPrefix + $0.ref.canonicalId, title: $0.name, symbol: "person.2",
                         unread: $0.unread)
        }
        return rows
    }

    /// The row's id back to what it opens; nil for a group that has left
    /// the list since the menu opened.
    static func pick(_ id: String, groups: [GroupRef]) -> Pick? {
        if id == directID { return .direct }
        guard id.hasPrefix(groupPrefix) else { return nil }
        let canonical = String(id.dropFirst(groupPrefix.count))
        return groups.first { $0.canonicalId == canonical }.map(Pick.group)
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
