import Combine
import Foundation

/// A page opened inside the tab, over the sections that opened it.
enum PodcastsPage: Hashable {
    case show(PodcastShowRef)
    case episode(PodcastEpisodeRef)
    case addFeed
    /// One of your shows and its editor (F4 P2-A). The String is the show's
    /// hex pubkey. New shows and episodes are made in the Audio sheet.
    case manageShow(String)
    case editShow(String)
}

/// The Podcasts tab's search, which shelves are expanded ("Show all"), and
/// the pages opened over it. None of it is remembered across launches.
@MainActor
final class PodcastsTabState: ObservableObject {
    static let shared = PodcastsTabState()

    @Published var query = ""
    @Published var expanded: Set<PodcastsPageSection> = []
    @Published var path: [PodcastsPage] = []

    var filter: PodcastsPageFilter { PodcastsPageFilter(query: query) }

    private init() {
        // Show / Sort were removed with the filter menu (Music-style plan §3).
        UserDefaults.standard.removeObject(forKey: "podcasts.show")
        UserDefaults.standard.removeObject(forKey: "podcasts.sort")
    }

    func open(_ page: PodcastsPage) { path.append(page) }
    func back() { _ = path.popLast() }

    func isExpanded(_ section: PodcastsPageSection) -> Bool { expanded.contains(section) }
    func toggleExpanded(_ section: PodcastsPageSection) {
        if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
    }
}
