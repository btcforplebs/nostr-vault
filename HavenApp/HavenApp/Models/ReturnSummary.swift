import Foundation

/// What came in while the app was away, as the one bottom pill shows it
/// ("5 mentions · 2 zaps · 1 DM"). Coming back used to put up a top pill and
/// a sound for nearly every arrival the relay caught up on, one after another;
/// on that first load back they are gathered here instead (Logen, 2026-10-14).
///
/// Pure Foundation so MediaLogicTests can compile and test it directly.
struct ReturnSummary: Equatable {
    /// What the pill counts, in the order it lists them.
    enum Category: Int, CaseIterable, Comparable {
        case mention, reply, zap, dm, reaction, repost, follower, other

        static func < (a: Category, b: Category) -> Bool { a.rawValue < b.rawValue }

        /// The marker type an arrival pill was raised for (see
        /// `LocalNotificationService.handle`).
        init(type: String) {
            switch type {
            // A quote of your note is a mention of you (the Mentions switch governs it).
            case "mention", "quote":     self = .mention
            case "reply":                self = .reply
            case "zap":                  self = .zap
            case "dm", "giftwrap":       self = .dm
            case "reaction":             self = .reaction
            case "repost":               self = .repost
            case "follow", "followers":  self = .follower
            default:                     self = .other
            }
        }

        func label(_ count: Int) -> String {
            let one = count == 1
            switch self {
            case .mention:  return one ? "mention" : "mentions"
            case .reply:    return one ? "reply" : "replies"
            case .zap:      return one ? "zap" : "zaps"
            case .dm:       return one ? "DM" : "DMs"
            case .reaction: return one ? "reaction" : "reactions"
            case .repost:   return one ? "repost" : "reposts"
            case .follower: return one ? "new follower" : "new followers"
            case .other:    return one ? "update" : "updates"
            }
        }
    }

    /// Past this many kinds the rest fold into "+N more", so the pill stays
    /// one line on a phone.
    static let maxListed = 3

    private var keys: [Category: Set<String>] = [:]

    /// Counts one arrival once, however many times it is announced (a relay
    /// marker and the system alert for the same event). False when `key` was
    /// already counted.
    @discardableResult
    mutating func add(type: String, key: String, group: String? = nil) -> Bool {
        // A group chat message is counted under its group's name, never as a DM.
        if type == GroupAlertRule.type {
            let name = GroupAlertRule.title(groupName: group)
            if groups[name] == nil { groupOrder.append(name) }
            return groups[name, default: []].insert(key).inserted
        }
        return keys[Category(type: type), default: []].insert(key).inserted
    }

    /// Group chat messages by group name, in the order the groups first came in.
    private var groups: [String: Set<String>] = [:]
    private var groupOrder: [String] = []

    var isEmpty: Bool { total == 0 }
    var total: Int { keys.values.reduce(0) { $0 + $1.count } + groups.values.reduce(0) { $0 + $1.count } }
    func count(_ category: Category) -> Int { keys[category]?.count ?? 0 }
    func count(group name: String) -> Int { groups[name]?.count ?? 0 }

    /// Only DMs and group chat messages came in: the pill points at Messages
    /// and opens the inbox, not the Vault list, which never shows group
    /// messages (Logen 2026-12-06).
    var onlyMessages: Bool { !isEmpty && keys.allSatisfy { $0.key == .dm || $0.value.isEmpty } }

    /// The one group, when only that group's messages came in: the pill
    /// opens its chat.
    var onlyGroup: String? {
        guard onlyMessages, count(.dm) == 0, groupOrder.count == 1 else { return nil }
        return groupOrder[0]
    }

    /// Each listed kind with its count and words, in pill order: groups
    /// ("2 in Bitcoin Chat") come right after DMs.
    private var parts: [(count: Int, text: String)] {
        var out: [(count: Int, text: String)] = []
        for category in Category.allCases {
            let n = count(category)
            if n > 0 { out.append((n, "\(n) \(category.label(n))")) }
            if category == .dm { out += groupParts }
        }
        return out
    }

    private var groupParts: [(count: Int, text: String)] {
        groupOrder.map { name in (count(group: name), "\(count(group: name)) in \(name)") }
    }

    /// "5 mentions · 2 zaps · 1 DM"; past `maxListed` kinds, "… · +4 more".
    var text: String {
        let present = parts
        var listed = present.prefix(Self.maxListed).map(\.text)
        let rest = present.dropFirst(Self.maxListed).reduce(0) { $0 + $1.count }
        if rest > 0 { listed.append("+\(rest) more") }
        return listed.joined(separator: " · ")
    }

    /// The same, for VoiceOver: commas, not dots.
    var spokenText: String {
        parts.map(\.text).joined(separator: ", ")
    }
}

/// When arrivals after a return are gathered into the bottom pill, and how
/// long that pill stays. Opens as the app comes back from the background;
/// arrivals inside it make no top pill and no sound of their own.
///
/// - Nothing arrives within `waitForFirst`: it closes, and anything later is
///   live and gets the ordinary top pill.
/// - Each arrival keeps it open `settle` longer, since the relay's catch-up
///   and the DM sync land in bursts over several seconds, but never past
///   `maximum` after the return: by then it is live traffic again.
/// - An event created before the return came in while you were away,
///   however late the relay hands it over, so it is gathered too, up to
///   `lateHorizon` after the return. It brings the pill back if it had gone,
///   but never a second sound.
/// - The pill stays at least `minimumShow` after an arrival brings it up, so
///   one arriving just before the close is still readable.
struct ReturnWindow: Equatable {
    static let waitForFirst: TimeInterval = 12
    static let settle: TimeInterval = 6
    static let maximum: TimeInterval = 30
    static let minimumShow: TimeInterval = 6
    static let lateHorizon: TimeInterval = 5 * 60

    let returnedAt: Date
    private(set) var firstArrival: Date?
    private(set) var lastArrival: Date?
    /// The last arrival gathered only because it was older than the return.
    private(set) var lastLateArrival: Date?

    init(returnedAt: Date) { self.returnedAt = returnedAt }

    /// Until when any arrival is gathered rather than shown as a top pill.
    var gathersUntil: Date {
        guard let lastArrival else { return returnedAt.addingTimeInterval(Self.waitForFirst) }
        return min(returnedAt.addingTimeInterval(Self.maximum), lastArrival.addingTimeInterval(Self.settle))
    }

    /// Until when the bottom pill shows. Nil while nothing has arrived: no pill.
    var showsUntil: Date? {
        guard let firstArrival else { return nil }
        var until = max(gathersUntil, firstArrival.addingTimeInterval(Self.minimumShow))
        if let lastLateArrival { until = max(until, lastLateArrival.addingTimeInterval(Self.minimumShow)) }
        return until
    }

    func gathers(at now: Date) -> Bool { now < gathersUntil }

    /// Whether an arrival at `now` for an event created at `createdAt` is
    /// gathered, and records it if so. `createdAt` nil (a DM, whose gift
    /// wrap carries a made-up time) is judged by the time window alone.
    mutating func arrive(at now: Date, createdAt: Date? = nil) -> Bool {
        if gathers(at: now) {
            if firstArrival == nil { firstArrival = now }
            lastArrival = now
            return true
        }
        guard let createdAt, createdAt < returnedAt,
              now < returnedAt.addingTimeInterval(Self.lateHorizon) else { return false }
        if firstArrival == nil { firstArrival = now }
        lastLateArrival = now
        return true
    }
}
