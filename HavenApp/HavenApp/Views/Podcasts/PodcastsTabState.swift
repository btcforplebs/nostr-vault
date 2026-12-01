import Combine
import Foundation

/// A page opened inside the tab, over the sections that opened it.
enum PodcastsPage: Hashable {
    case show(PodcastShowRef)
    case episode(PodcastEpisodeRef)
    case addFeed
}

/// The Podcasts tab's Show / Sort choice and search, which sections are
/// expanded ("Show all"), and the pages opened over it. Show and Sort are
/// remembered across launches; the search, expansions and pages are not.
@MainActor
final class PodcastsTabState: ObservableObject {
    static let shared = PodcastsTabState()
    static let showKey = "podcasts.show"
    static let sortKey = "podcasts.sort"

    @Published var show: PodcastsShowFilter {
        didSet { UserDefaults.standard.set(show.rawValue, forKey: Self.showKey) }
    }
    @Published var sort: PodcastsSortOrder {
        didSet { UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey) }
    }
    @Published var query = ""
    @Published var expanded: Set<PodcastsPageSection> = []
    @Published var path: [PodcastsPage] = []

    var filter: PodcastsPageFilter { PodcastsPageFilter(show: show, sort: sort, query: query) }

    private init() {
        let d = UserDefaults.standard
        show = d.string(forKey: Self.showKey).flatMap(PodcastsShowFilter.init(rawValue:)) ?? .all
        sort = d.string(forKey: Self.sortKey).flatMap(PodcastsSortOrder.init(rawValue:)) ?? .mostShared
    }

    func open(_ page: PodcastsPage) { path.append(page) }
    func back() { _ = path.popLast() }

    func isExpanded(_ section: PodcastsPageSection) -> Bool { expanded.contains(section) }
    func toggleExpanded(_ section: PodcastsPageSection) {
        if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
    }
}
