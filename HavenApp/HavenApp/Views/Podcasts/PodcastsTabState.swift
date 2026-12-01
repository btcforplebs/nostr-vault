import Combine
import Foundation

/// The Podcasts tab's three parts.
enum PodcastsSection: String, CaseIterable, Identifiable {
    case follows
    case subscribed
    case add

    var id: String { rawValue }

    var title: String {
        switch self {
        case .follows: return "From your follows"
        case .subscribed: return "Subscribed"
        case .add: return "Add RSS link"
        }
    }

    var shortTitle: String {
        switch self {
        case .follows: return "Follows"
        case .subscribed: return "Subscribed"
        case .add: return "Add link"
        }
    }
}

/// A page opened inside the tab, over the section that opened it.
enum PodcastsPage: Hashable {
    case show(PodcastShowRef)
    case episode(PodcastEpisodeRef)
}

/// Which part of the Podcasts tab shows, and the pages opened over it.
/// The section is remembered across launches; pages are not.
@MainActor
final class PodcastsTabState: ObservableObject {
    static let shared = PodcastsTabState()
    static let storageKey = "podcasts.section"

    @Published var section: PodcastsSection {
        didSet { UserDefaults.standard.set(section.rawValue, forKey: Self.storageKey) }
    }
    @Published var path: [PodcastsPage] = []

    private init() {
        section = UserDefaults.standard.string(forKey: Self.storageKey).flatMap(PodcastsSection.init(rawValue:)) ?? .follows
    }

    func open(_ page: PodcastsPage) { path.append(page) }
    func back() { _ = path.popLast() }
}
