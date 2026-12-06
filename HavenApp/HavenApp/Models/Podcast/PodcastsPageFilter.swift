import Foundation

/// The page's shelves, top to bottom (Music-style plan §2).
enum PodcastsPageSection: String, CaseIterable, Sendable {
    case follows
    /// "Boosted by people you follow" (`PodcastBoosts`).
    case boosted
    case people
    case newShows
    case newEpisodes
    case myShows

    /// How many items show before "Show all". Nil: no cap (a sideways shelf).
    var cap: Int? {
        switch self {
        case .follows, .boosted: return 8
        case .newEpisodes: return 5
        case .people, .newShows, .myShows: return nil
        }
    }
}

/// One discovered show, Nostr or RSS, so both order and split together.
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

/// The Podcasts page's search, split and cap rules, kept pure so the three
/// platforms pin the same cases (Android `PodcastsPageFilter.kt`, web
/// `podcasts-page-model.js`).
struct PodcastsPageFilter: Equatable, Sendable {
    var query: String = ""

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

    /// Your web's rows ("Shared by your follows") and Hop 2's rows ("New
    /// shows to try").
    static func split(_ rows: [PodcastDiscoveryRow]) -> (follows: [PodcastDiscoveryRow], newShows: [PodcastDiscoveryRow]) {
        (rows.filter { $0.people.ring == .web }, rows.filter { $0.people.ring == .circle })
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
