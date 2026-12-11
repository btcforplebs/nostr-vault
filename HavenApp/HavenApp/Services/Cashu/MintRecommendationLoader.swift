import Foundation

/// Reads the NIP-87 mint recommendations (kind 38000, `k` 38172) by the
/// people the active account follows from its read relays, for the set-up
/// list (`MintRecommendations`). A failed or empty read leaves the suggested
/// mints only: never an error the user has to deal with.
@MainActor
final class MintRecommendationLoader: ObservableObject {
    @Published private(set) var rows: [MintRecommendations.Row] = MintRecommendations.rows(counts: [:])
    @Published private(set) var loading = false

    /// Authors per request: big follow lists go in chunks.
    private static let chunk = 250
    private static let maxRelays = 6

    func load() async {
        let follows = Set(FeedService.shared.followedPubkeys.map { $0.lowercased() })
        guard !follows.isEmpty, !loading else { return }
        loading = true
        defer { loading = false }
        let config = ConfigService.shared.config
        var relays: [String] = []
        for r in config.readRelays + config.writeRelays where !relays.contains(r) && r.hasPrefix("wss://") {
            relays.append(r)
        }
        relays = Array(relays.prefix(Self.maxRelays))
        let authors = Array(follows).sorted()
        let batches = stride(from: 0, to: authors.count, by: Self.chunk).map {
            Array(authors[$0..<min($0 + Self.chunk, authors.count)])
        }
        let events = await withTaskGroup(of: [NostrEvent].self) { group in
            for batch in batches {
                let filter: [String: Any] = ["kinds": [MintRecommendations.recommendationKind],
                                             "#k": ["\(MintRecommendations.cashuMintKind)"],
                                             "authors": batch, "limit": 500]
                group.addTask { await NostrService.shared.fetchEvents(filter: filter, from: relays) }
            }
            var all: [NostrEvent] = []
            for await found in group { all += found }
            return all
        }
        let counts = MintRecommendations.counts(events.map { .init(author: $0.pubkey, tags: $0.tags) }, follows: follows)
        rows = MintRecommendations.rows(counts: counts)
    }

    /// A pasted mint the user checked joins the list (top), named by its info.
    func add(_ info: CashuMintProbe.Info) {
        if let i = rows.firstIndex(where: { $0.url == info.url }) {
            rows[i].name = info.name
            return
        }
        rows.insert(.init(url: info.url, name: info.name, recommenders: 0,
                          suggested: MintRecommendations.suggested.contains(info.url)), at: 0)
    }
}
