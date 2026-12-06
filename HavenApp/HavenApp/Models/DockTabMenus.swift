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
    /// The row that opens the Groups list, when not every group fits.
    static let allGroupsID = "groups"

    struct GroupRow: Equatable {
        let ref: GroupRef
        let name: String
        let unread: Bool
    }

    enum Pick: Equatable {
        case direct
        case group(GroupRef)
        /// The Groups list (the menu had no room for every group).
        case allGroups
    }

    /// `showing` is the list on screen when Messages is the tab you are on,
    /// nil otherwise; only DM can be marked current (a group opens over the
    /// Groups list, which has no row here).
    ///
    /// `maxRows` is how many rows fit on screen. With more groups than fit
    /// (about 17 on an iPhone ran off the top), the unread groups are kept
    /// first, then the rest in list order, and the top row is All groups,
    /// which opens the Groups list and carries the dot of any group left out.
    static func items(directUnread: Bool, groups: [GroupRow], showing: MessagesTab?,
                      maxRows: Int = .max) -> [DockMenuItem] {
        var rows = [DockMenuItem(id: directID, title: "DM", symbol: "bubble.left.and.bubble.right",
                                 unread: directUnread, current: showing == .direct)]
        let shown = fitting(groups, room: maxRows - 1)
        rows += shown.map {
            DockMenuItem(id: groupPrefix + $0.ref.canonicalId, title: $0.name, symbol: "person.2",
                         unread: $0.unread)
        }
        if shown.count < groups.count {
            let leftOut = groups.filter { g in !shown.contains { $0.ref == g.ref } }
            rows.append(DockMenuItem(id: allGroupsID, title: "All groups", symbol: "ellipsis.circle",
                                     unread: leftOut.contains(where: \.unread)))
        }
        return rows
    }

    /// The groups that fit in `room` rows, in list order: all of them when
    /// they fit, otherwise one row goes to All groups and the rest are
    /// filled unread first.
    static func fitting(_ groups: [GroupRow], room: Int) -> [GroupRow] {
        guard groups.count > room else { return groups }
        let take = max(0, room - 1)
        let unread = groups.indices.filter { groups[$0].unread }
        let read = groups.indices.filter { !groups[$0].unread }
        let kept = Set((unread + read).prefix(take))
        return groups.indices.filter(kept.contains).map { groups[$0] }
    }

    /// The row's id back to what it opens; nil for a group that has left
    /// the list since the menu opened.
    static func pick(_ id: String, groups: [GroupRef]) -> Pick? {
        if id == directID { return .direct }
        if id == allGroupsID { return .allGroups }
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

// MARK: - Room

/// How many hold-menu rows fit in the room the screen leaves: the rows are
/// 42 pt with 2 pt between them, inside 6 pt of padding, 10 pt clear of the
/// tab and 12 pt clear of the safe area's top. Never fewer than 3 (DM, one
/// group, All groups).
enum DockMenuRoom {
    static let rowHeight: Double = 44
    static let chrome: Double = 6 * 2 + 10 + 12

    static func rows(room: Double) -> Int {
        max(3, Int(((room - chrome + 2) / rowHeight).rounded(.down)))
    }
}
