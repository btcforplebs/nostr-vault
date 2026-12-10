import Foundation

/// One row of the feed picker: a feed, or By person. By person is the
/// Following feed grouped by author (ByPersonStore), not a feed of its own,
/// but in the picker it is starred, unstarred and ordered like any feed
/// (Logen fa5006a0). Stored with the feeds as raw values (`FeedMenuOrder`).
enum FeedMenuEntry: Hashable {
    case feed(FeedMode)
    case byPerson

    /// By person's raw value. Not a FeedMode raw value, so it can't collide.
    static let byPersonRaw = "byPerson"
    static let byPersonTitle = "By person"
    static let byPersonSymbol = "person.crop.rectangle.stack"

    init?(rawValue: String) {
        if rawValue == Self.byPersonRaw { self = .byPerson }
        else if let mode = FeedMode(rawValue: rawValue) { self = .feed(mode) }
        else { return nil }
    }

    var rawValue: String {
        switch self {
        case .feed(let mode): return mode.rawValue
        case .byPerson: return Self.byPersonRaw
        }
    }

    var displayName: String {
        switch self {
        case .feed(let mode): return mode.displayName
        case .byPerson: return Self.byPersonTitle
        }
    }

    var symbolName: String {
        switch self {
        case .feed(let mode): return mode.symbolName
        case .byPerson: return Self.byPersonSymbol
        }
    }

    /// Every entry in the default order: By person right after Following,
    /// where it has always been listed.
    static var allCases: [FeedMenuEntry] {
        FeedMode.allCases.flatMap { mode -> [FeedMenuEntry] in
            mode == .following ? [.feed(mode), .byPerson] : [.feed(mode)]
        }
    }

    /// Starred out of the box: same six as Android and web (By person is
    /// under More feeds until starred). A starred list saved before By
    /// person could be starred keeps it (`legacyStarred`).
    static let defaultStarred: [FeedMenuEntry] = [
        .feed(.following), .feed(.discovery), .feed(.popular), .feed(.media), .feed(.reels), .feed(.live),
    ]

    static let pinned = FeedMenuEntry.feed(.following)

    /// Every entry, in the reader's order: the editor's list and "More feeds".
    static func menuOrder(_ orderRaw: String) -> [FeedMenuEntry] {
        FeedMenuOrder.ordered(stored: FeedMenuOrder.decode(orderRaw), defaults: allCases.map(\.rawValue))
            .compactMap(FeedMenuEntry.init(rawValue:))
    }

    /// The entries the picker lists (the starred ones, at most
    /// `FeedMenuOrder.starredCap`), in the reader's order. `starredRaw` is
    /// the saved starred list (nil: never saved); `legacyStarredRaw` is one
    /// saved before By person could be starred, read only when `starredRaw`
    /// is nil, with By person added since it was always listed then.
    static func starred(order orderRaw: String, hidden hiddenRaw: String, starred starredRaw: String?,
                        legacyStarred legacyStarredRaw: String? = nil) -> [FeedMenuEntry] {
        let stored = starredRaw.map(FeedMenuOrder.decode)
            ?? legacyStarredRaw.map { FeedMenuOrder.decode($0) + [byPersonRaw] }
        return FeedMenuOrder.starred(stored: stored,
                                     order: FeedMenuOrder.decode(orderRaw),
                                     legacyHidden: FeedMenuOrder.decode(hiddenRaw),
                                     defaults: allCases.map(\.rawValue),
                                     defaultStarred: defaultStarred.map(\.rawValue),
                                     pinned: pinned.rawValue)
            .compactMap(FeedMenuEntry.init(rawValue:))
    }
}

extension FeedMenuEntry {
    /// The starred list, saved with By person in it. `FeedMode.menuStarredKey`
    /// is the list saved before, which never held By person.
    static let starredKey = "feedMenu.starred.v2"

    /// The starred entries, read straight from settings, for menus built on demand.
    static var starredFromSettings: [FeedMenuEntry] {
        let defaults = UserDefaults.standard
        return starred(order: defaults.string(forKey: FeedMode.menuOrderKey) ?? "",
                       hidden: defaults.string(forKey: FeedMode.menuHiddenKey) ?? "",
                       starred: defaults.string(forKey: starredKey),
                       legacyStarred: defaults.string(forKey: FeedMode.menuStarredKey))
    }
}
