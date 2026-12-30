import Foundation

/// The Groups feed (Feed tab): one group relay at a time, and only what that
/// relay has. These are its rules; `GroupsFeedStore` keeps the state and
/// `GroupsFeedModel` reads the posts. Pure, so `MediaLogicTests` compiles it.

/// The buttons of the row under the bar, in their order.
enum GroupsFeedTab: String, Codable, CaseIterable, Identifiable {
    case notes, media, live, voice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .notes: return "Notes"
        case .media: return "Media"
        case .live: return "Live"
        case .voice: return "Voice"
        }
    }
}

/// What is open: one of the row's feeds, or a special feed of the relay ("…").
enum GroupsFeedSpot: Codable, Equatable {
    case tab(GroupsFeedTab)
    case feed(RelayFeed)

    /// The address its posts are read at.
    func address(on relayURL: String) -> String {
        if case .feed(let feed) = self { return feed.address(on: relayURL) }
        return relayURL
    }
}

/// Where the account last was, and what each relay turned out to have, so
/// the feed opens there with the right buttons before the relay answers.
/// Saved per account (`GroupsFeedStore`).
struct GroupsFeedPlaces: Codable, Equatable {
    struct Known: Codable, Equatable {
        var spot: GroupsFeedSpot?
        /// Posts of these kinds came from the relay.
        var has: Set<GroupsFeedTab> = []
        /// The whole relay was read and it keeps no notes.
        var noNotes = false
        /// When it was last open, so the oldest is dropped first.
        var usedAt = 0
    }

    var relay: String?
    var known: [String: Known] = [:]
    static let cap = 40

    static func key(_ account: String) -> String { "groups.feed.v1.\(account)" }

    /// The relay to show: the last one while you're still on it, else the
    /// first of `joined`. `joined` is nil until your list came in: the last
    /// one shows meanwhile.
    func current(joined: [String]?) -> String? {
        guard let joined else { return relay }
        if let relay, joined.contains(relay) { return relay }
        return joined.first
    }

    mutating func open(_ url: String, at spot: GroupsFeedSpot? = nil, now: Int) {
        relay = url
        known[url, default: Known()].usedAt = now
        if let spot { known[url]?.spot = spot }
        for old in known.sorted(by: { $0.value.usedAt > $1.value.usedAt }).dropFirst(Self.cap) { known[old.key] = nil }
    }

    /// The relay's posts so far. `complete`: that is everything it keeps.
    mutating func found(notes: Bool, media: Bool, complete: Bool, on url: String) {
        guard var entry = known[url] else { return }
        if notes { entry.has.insert(.notes); entry.noNotes = false }
        if media { entry.has.insert(.media) }
        if complete {
            if !notes { entry.has.remove(.notes); entry.noNotes = true }
            if !media { entry.has.remove(.media) }
        }
        if known[url] != entry { known[url] = entry }
    }

    /// Whether your groups on `url` have voice rooms, once all of them told.
    mutating func voice(_ rooms: Bool, on url: String) {
        guard var entry = known[url], entry.has.contains(.voice) != rooms else { return }
        if rooms { entry.has.insert(.voice) } else { entry.has.remove(.voice) }
        known[url] = entry
    }

    /// The feeds `url` has, for the row. `streams`: it has live video.
    func tabs(_ url: String, streams: Bool) -> [GroupsFeedTab] {
        let entry = known[url] ?? Known()
        var has = entry.has
        if streams { has.insert(.live) } else { has.remove(.live) }
        // Notes stands until the relay turns out to have none, and when there is nothing else.
        if !entry.noNotes || has.isEmpty { has.insert(.notes) }
        return GroupsFeedTab.allCases.filter(has.contains)
    }

    /// What opens on `url`: the last one there, while the relay still has it.
    func spot(_ url: String, tabs: [GroupsFeedTab]) -> GroupsFeedSpot {
        switch known[url]?.spot {
        case .feed(let feed)?: return .feed(feed)
        case .tab(let tab)? where tabs.contains(tab): return .tab(tab)
        default: return .tab(tabs.first ?? .notes)
        }
    }
}

/// The special feeds "…" lists: the ones anyone may read. The rest want a
/// sign-in of their own, as on the relay's page.
enum GroupsFeedMenu {
    static func feeds(_ answer: RelayPageAnswer?) -> [RelayFeed] {
        (answer?.feeds ?? []).filter { $0.readers == .anyone }
    }
}

/// What the Groups feed asks a relay for and keeps.
enum GroupsFeedRules {
    static let firstPage = 100
    static let olderPage = 60
    static let maxPosts = 600
    /// Kept on the device for the next open.
    static let saved = 60
    /// NIP-71 videos: in Media only.
    static let videoKinds = [21, 22]
    static let noteKinds = [1, 6, 1068, 20]
    static var kinds: [Int] { noteKinds + videoKinds }

    /// The newest posts. Pictures and videos are asked for on their own too,
    /// so a chatty relay still fills Media.
    static func newest() -> [[String: Any]] {
        [["kinds": kinds, "limit": firstPage], ["kinds": [20] + videoKinds, "limit": 40]]
    }

    static func older(than seconds: Int) -> [String: Any] {
        ["kinds": kinds, "limit": olderPage, "until": max(0, seconds - 1)]
    }

    /// A post carrying a group's `h` tag belongs to that group's chat, not
    /// to a feed whose posts can be reposted anywhere.
    static func isGroupContent(_ tags: [[String]]) -> Bool {
        tags.contains { $0.count >= 2 && $0[0] == "h" }
    }

    /// Whether the saved posts are too far behind what just came: a full
    /// page of only new ones leaves a hole, so the saved ones go.
    static func leavesHole(received: Int, overlapped: Bool) -> Bool { received >= firstPage && !overlapped }

    /// Posts above the one you are reading: they wait until you are at the top.
    static func waiting(_ next: [String], showing: String?, atTop: Bool) -> Int {
        guard !atTop, let showing, let at = next.firstIndex(of: showing) else { return 0 }
        return at
    }
}

extension FeedMenuEntry {
    /// Set once Groups was starred for someone in a group (or there was no
    /// room): taking the star off again sticks.
    static let groupsOfferedKey = "feedMenu.groupsOffered.v1"

    /// `starred` with Groups in it, for someone's first group. nil when it is
    /// there already or the picker is full.
    static func starringGroups(_ starred: [FeedMenuEntry]) -> [FeedMenuEntry]? {
        guard !starred.contains(.feed(.groups)), starred.count < FeedMenuOrder.starredCap else { return nil }
        return starred + [.feed(.groups)]
    }
}
