import Foundation

/// Which sections the Podcasts page shows (top-right menu, "Show").
enum PodcastsShowFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case mine
    case follows
    case hop2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .mine: return "My shows"
        case .follows: return "Follows"
        case .hop2: return "Hop 2"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .mine: return "star"
        case .follows: return "person.2"
        case .hop2: return "person.3"
        }
    }
}

/// How discovery rows and new episodes are ordered (top-right menu, "Sort").
enum PodcastsSortOrder: String, CaseIterable, Identifiable, Sendable {
    /// Discovery's own order: your web first, then more people, then newest.
    case mostShared
    /// Newest share first (`people.latest`), no fetch.
    case recentlyShared
    /// Newest episode first, for rows whose episodes are already loaded;
    /// rows not loaded yet keep "Most shared" order after them.
    case newestEpisode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mostShared: return "Most shared"
        case .recentlyShared: return "Recently shared"
        case .newestEpisode: return "Newest episode"
        }
    }
}

/// The page's sections, top to bottom.
enum PodcastsPageSection: String, CaseIterable, Sendable {
    case myShows
    case newEpisodes
    case follows
    case hop2
    case mentioned

    /// How many rows show before "Show all" (Tom's plan §2). Nil: no cap.
    var cap: Int? {
        switch self {
        case .myShows: return nil
        case .newEpisodes: return 5
        case .follows: return 8
        case .hop2: return 5
        case .mentioned: return 3
        }
    }
}

/// One discovered show, Nostr or RSS, so both sort and split together.
enum PodcastDiscoveryRow: Hashable, Sendable, Identifiable {
    case show(DiscoveredNostrShow)
    case feed(DiscoveredPodcastFeed)

    var id: String {
        switch self {
        case .show(let s): return "p:" + s.pubkey
        case .feed(let f): return "url:" + f.url
        }
    }

    var people: PodcastDiscoveryPeople {
        switch self {
        case .show(let s): return s.people
        case .feed(let f): return f.people
        }
    }
}

/// The Podcasts page's Show / Sort / search rules, kept pure so the three
/// platforms pin the same cases (Android `PodcastsPageFilter.kt`, web
/// `podcasts-page-filter.js`).
struct PodcastsPageFilter: Equatable, Sendable {
    var show: PodcastsShowFilter = .all
    var sort: PodcastsSortOrder = .mostShared
    var query: String = ""

    /// Anything other than the defaults: the menu icon fills.
    var isFiltered: Bool { show != .all || sort != .mostShared }

    func isVisible(_ section: PodcastsPageSection) -> Bool {
        switch show {
        case .all: return true
        case .mine: return section == .myShows || section == .newEpisodes
        case .follows: return section == .follows
        case .hop2: return section == .hop2
        }
    }

    // MARK: - Search

    /// True when every word of the query is in one of `texts`, ignoring
    /// case and accents. An empty query matches everything.
    func matches(_ texts: [String?]) -> Bool {
        Self.matches(query: query, texts)
    }

    static func matches(query: String, _ texts: [String?]) -> Bool {
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let hay = texts.compactMap { $0 }.map(fold).joined(separator: "\n")
        return words.allSatisfy { hay.contains($0) }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    // MARK: - Discovery rows

    /// Shows and feeds in one list, in discovery's order (Most shared).
    static func merged(shows: [DiscoveredNostrShow], feeds: [DiscoveredPodcastFeed]) -> [PodcastDiscoveryRow] {
        let rows = shows.map(PodcastDiscoveryRow.show) + feeds.map(PodcastDiscoveryRow.feed)
        return stableSorted(rows) { a, b in
            let x = a.people, y = b.people
            if x.ring != y.ring { return x.ring > y.ring }
            if x.count != y.count { return x.count > y.count }
            if x.latest != y.latest { return x.latest > y.latest }
            return nil
        }
    }

    /// Your web's rows and Hop 2's rows.
    static func split(_ rows: [PodcastDiscoveryRow]) -> (follows: [PodcastDiscoveryRow], hop2: [PodcastDiscoveryRow]) {
        (rows.filter { $0.people.ring == .web }, rows.filter { $0.people.ring == .circle })
    }

    /// Orders rows already in Most-shared order. `newest` is a row's newest
    /// episode date when it is known without a fetch.
    func sorted<T>(_ rows: [T], latestShare: (T) -> Int64, newest: (T) -> Date?) -> [T] {
        switch sort {
        case .mostShared:
            return rows
        case .recentlyShared:
            return Self.stableSorted(rows) { a, b in
                let x = latestShare(a), y = latestShare(b)
                return x == y ? nil : x > y
            }
        case .newestEpisode:
            return Self.stableSorted(rows) { a, b in
                switch (newest(a), newest(b)) {
                case let (x?, y?): return x == y ? nil : x > y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return nil
                }
            }
        }
    }

    // MARK: - New episodes

    /// The latest episodes across your shows, newest first, each once.
    static func newEpisodes(_ episodes: [PodcastEpisodeRef]) -> [PodcastEpisodeRef] {
        var seen = Set<String>()
        let unique = episodes.filter { seen.insert($0.playKey).inserted }
        return stableSorted(unique) { a, b in
            switch (a.published, b.published) {
            case let (x?, y?): return x == y ? nil : x > y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return nil
            }
        }
    }

    // MARK: - Caps

    /// The rows a section shows: its cap unless "Show all" is on.
    static func capped<T>(_ rows: [T], _ section: PodcastsPageSection, expanded: Bool) -> [T] {
        guard !expanded, let cap = section.cap, rows.count > cap else { return rows }
        return Array(rows.prefix(cap))
    }

    /// Whether a section has rows past its cap.
    static func hasMore(_ count: Int, _ section: PodcastsPageSection) -> Bool {
        guard let cap = section.cap else { return false }
        return count > cap
    }

    /// Sort keeping the incoming order where `before` returns nil (a tie).
    private static func stableSorted<T>(_ rows: [T], before: (T, T) -> Bool?) -> [T] {
        rows.enumerated().sorted { a, b in
            before(a.element, b.element) ?? (a.offset < b.offset)
        }.map(\.element)
    }
}
