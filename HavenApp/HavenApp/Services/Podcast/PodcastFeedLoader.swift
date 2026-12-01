import Foundation

/// Fetches and parses one show's RSS feed on the device (no directory, no
/// proxy: Logen 2026-11-20). Held in memory for half an hour; one fetch in
/// flight per feed serves every row and page asking for it.
@MainActor
final class PodcastFeedLoader: ObservableObject {
    static let shared = PodcastFeedLoader()

    enum State: Equatable {
        case loading
        case loaded(PodcastFeed)
        case failed(String)
    }

    @Published private(set) var states: [String: State] = [:]
    private var loadedAt: [String: Date] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]

    static let keepFor: TimeInterval = 30 * 60
    static let timeout: TimeInterval = 20

    private init() {}

    func state(_ url: String) -> State? { states[PodcastSubscription.feedKey(url)] }

    func feed(_ url: String) -> PodcastFeed? {
        if case .loaded(let feed) = state(url) { return feed }
        return nil
    }

    /// Fetches `url` unless a fresh copy is held (`force` always).
    func load(_ url: String, force: Bool = false) async {
        let key = PodcastSubscription.feedKey(url)
        if let task = inFlight[key] { await task.value; return }
        if !force, case .loaded = states[key], let at = loadedAt[key],
           Date().timeIntervalSince(at) < Self.keepFor { return }
        if states[key] == nil || force { states[key] = .loading }
        let task = Task { [weak self] in
            let result = await Self.fetch(url)
            guard let self else { return }
            switch result {
            case .success(let feed):
                self.states[key] = .loaded(feed)
                self.loadedAt[key] = Date()
            case .failure(let error):
                // Keep a copy we already had over a failed refresh.
                if case .loaded = self.states[key] {} else { self.states[key] = .failed(error.message) }
            }
            self.inFlight[key] = nil
        }
        inFlight[key] = task
        await task.value
    }

    struct LoadError: Error {
        let message: String
    }

    nonisolated static func fetch(_ url: String) async -> Result<PodcastFeed, LoadError> {
        guard let u = URL(string: url) else { return .failure(LoadError(message: "That isn't a web link.")) }
        var request = URLRequest(url: u, timeoutInterval: timeout)
        request.setValue("application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5",
                         forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(LoadError(message: "The show's server answered \(http.statusCode)."))
            }
            guard data.count <= PodcastFeedParser.maxFeedBytes else {
                return .failure(LoadError(message: "This feed is too big to read."))
            }
            guard let feed = PodcastFeedParser.parse(data, feedURL: url) else {
                return .failure(LoadError(message: "That link isn't a podcast feed."))
            }
            return .success(feed)
        } catch {
            return .failure(LoadError(message: "Couldn't reach the show's server."))
        }
    }
}
