import Combine
import Foundation

/// Finds podcasts through Nostr alone (Audio plan B5): what your follows and
/// Hop 2 list, publish and talk about. No directory, no proxy, no fountain.fm
/// page reads (Logen 2026-11-25); follows plus Hop 2 through the WoT gate
/// (Logen 2026-12-01). The rules live in `PodcastDiscoveryIndex`; this type
/// only asks relays and republishes the result.
///
/// Relays, following the feed's rule (no relay the owner did not pick or a
/// follow did not list, Logen 2026-11-08):
/// - follows: the owner's read relays plus each follow's NIP-65 write
///   relays, through the feed's outbox planner (`FeedOutboxPlan`);
/// - Hop 2: the read relays with no author filter, kept only when the gate
///   judges the signer inside or one hop out;
/// - NIP-F4 shows someone listed: their own events, from the read relays and
///   their write relays.
///
/// Results stay in memory; nothing is written. Android twin:
/// `service/podcast/PodcastDiscovery.kt` with the same index rules.
@MainActor
final class PodcastDiscovery: ObservableObject {
    static let shared = PodcastDiscovery()

    @Published private(set) var result = PodcastDiscoveryResult()
    @Published private(set) var isLoading = false
    @Published private(set) var lastLoadedAt: Date?

    private var index = PodcastDiscoveryIndex()
    /// Follows' boost receipts, checked once when fetched (`PodcastBoostReceipt`).
    private var receipts: [PodcastBoostReceipt] = []
    private var loadTask: Task<Void, Never>?
    private var webWatch: AnyCancellable?

    /// Results older than this are refetched when the tab opens again.
    static let staleAfter: TimeInterval = 15 * 60
    /// Authors per filter: relays commonly cap a filter near 1,000 keys.
    static let authorChunk = 400
    static let podcastTagKinds = [PodcastID.episode("").kind, PodcastID.show("").kind]

    private init() {}

    func loadIfNeeded() {
        if isLoading { return }
        if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < Self.staleAfter { return }
        refresh()
    }

    func refresh() {
        loadTask?.cancel()
        watchWeb()
        isLoading = true
        let feed = FeedService.shared
        let follows = feed.followedPubkeys
        let readRelays = ConfigService.shared.config.readRelays
        feed.requestRelayLists(for: Set(follows))
        let outbox = FeedOutboxPlan.plan(follows: follows, writeRelays: NostrService.shared.outboxRelays,
                                         feedRelays: readRelays)
        loadTask = Task { [weak self] in
            let events = await Self.fetchRound(follows: follows, readRelays: readRelays, outbox: outbox)
            guard let self, !Task.isCancelled else { return }
            var index = PodcastDiscoveryIndex()
            index.ingest(events)
            let receipts = await Self.receipts(in: events)
            guard !Task.isCancelled else { return }
            // NIP-F4 shows people listed: fetch their own metadata + episodes.
            let listed = index.result(in: FeedService.shared.feedGate).shows
                .filter { $0.episodes.isEmpty }.map(\.pubkey)
            if !listed.isEmpty {
                let more = await Self.fetchShows(listed, readRelays: readRelays)
                guard !Task.isCancelled else { return }
                index.ingest(more)
            }
            // Hosts a 10154 names: their own 10064/10164 back the claim.
            let hosts = index.namedHosts
            if !hosts.isEmpty {
                let lists = await Self.fetchHostClaims(hosts, readRelays: readRelays)
                guard !Task.isCancelled else { return }
                index.ingest(lists)
            }
            self.index = index
            self.receipts = receipts
            self.rebuild()
            self.isLoading = false
            self.lastLoadedAt = Date()
        }
    }

    /// Re-judges what was fetched when the web changes (a follow, a block,
    /// a mute) without asking the relays again.
    private func rebuild() {
        let web = FeedService.shared.feedGate
        var next = index.result(in: web)
        // "People you follow": follows only, and never someone the web blocks
        // or mutes.
        let follows = Set(FeedService.shared.followedPubkeys.map { $0.lowercased() })
        next.boosts = PodcastBoosts.build(
            receipts: receipts, notes: index.boostNotes, now: Int64(Date().timeIntervalSince1970),
            isFollow: { follows.contains($0) && WebGate.judge(WebGate.Subject(signer: $0), in: web, reach: .webAndLoose) == .inside })
        result = next
    }

    /// Checks each receipt's zap request signature off the main thread.
    private static func receipts(in events: [PodcastDiscoveryEvent]) async -> [PodcastBoostReceipt] {
        let raw = events.filter { $0.kind == PodcastBoostReceipt.receiptKind }
        guard !raw.isEmpty else { return [] }
        return await Task.detached(priority: .userInitiated) {
            raw.compactMap { PodcastBoostReceipt($0, verify: { NostrEventVerifier.isValid(json: $0) }) }
        }.value
    }

    private func watchWeb() {
        guard webWatch == nil else { return }
        webWatch = TrustPathService.webChanged
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.rebuild() }
    }

    // MARK: - Relay rounds

    /// Every query of the first round, in parallel.
    private static func fetchRound(follows: [String], readRelays: [String],
                                   outbox: [String: [String]]) async -> [PodcastDiscoveryEvent] {
        var jobs: [(filter: [String: Any], relays: [String])] = []
        let since = Int(Date().timeIntervalSince1970) - Int(PodcastBoosts.window)
        func forAuthors(_ authors: [String], on relays: [String]) {
            guard !relays.isEmpty else { return }
            for chunk in stride(from: 0, to: authors.count, by: authorChunk).map({ Array(authors[$0..<min($0 + authorChunk, authors.count)]) }) {
                jobs.append((["kinds": PodcastDiscoveryKind.lists, "authors": chunk, "limit": 500], relays))
                jobs.append((["kinds": [PodcastDiscoveryKind.note], "authors": chunk,
                              "#k": podcastTagKinds, "limit": 500], relays))
                // Boost receipts sent by these follows (`P`), from the same
                // relays: the app writes them to the booster's own relays.
                jobs.append((["kinds": [PodcastBoostReceipt.receiptKind], "#P": chunk, "#k": podcastTagKinds,
                              "since": since, "limit": 500], relays))
            }
        }
        forAuthors(follows, on: readRelays)
        for (relay, authors) in outbox { forAuthors(authors, on: [relay]) }
        // Hop 2: anyone, judged by the gate afterwards.
        if !readRelays.isEmpty {
            jobs.append((["kinds": PodcastDiscoveryKind.lists, "limit": 300], readRelays))
            jobs.append((["kinds": [PodcastDiscoveryKind.note], "#k": podcastTagKinds, "limit": 500], readRelays))
        }
        return await run(jobs)
    }

    private static func fetchShows(_ shows: [String], readRelays: [String]) async -> [PodcastDiscoveryEvent] {
        let outbox = NostrService.shared.outboxRelays
        var jobs: [(filter: [String: Any], relays: [String])] = []
        let filter: [String: Any] = ["kinds": [PodcastDiscoveryKind.nativeShow, PodcastDiscoveryKind.nativeEpisode],
                                     "authors": Array(shows.prefix(authorChunk)), "limit": 300]
        let relays = Set(readRelays + shows.flatMap { outbox[$0] ?? [] })
        if !relays.isEmpty { jobs.append((filter, Array(relays))) }
        return await run(jobs)
    }

    /// The hosts' authored-podcasts lists (10064 and 10164), from the read
    /// relays and each host's write relays.
    static func fetchHostClaims(_ hosts: [String], readRelays: [String]) async -> [PodcastDiscoveryEvent] {
        let outbox = NostrService.shared.outboxRelays
        FeedService.shared.requestRelayLists(for: Set(hosts))
        var jobs: [(filter: [String: Any], relays: [String])] = []
        for start in stride(from: 0, to: hosts.count, by: authorChunk) {
            let chunk = Array(hosts[start..<min(start + authorChunk, hosts.count)])
            let relays = Set(readRelays + chunk.flatMap { outbox[$0] ?? [] })
            guard !relays.isEmpty else { continue }
            jobs.append((["kinds": PodcastDiscoveryKind.authoredPodcasts, "authors": chunk,
                          "limit": chunk.count * 2], Array(relays)))
        }
        return await run(jobs)
    }

    private static func run(_ jobs: [(filter: [String: Any], relays: [String])]) async -> [PodcastDiscoveryEvent] {
        let nostr = NostrService.shared
        var seen = Set<String>()
        var out: [PodcastDiscoveryEvent] = []
        await withTaskGroup(of: [NostrEvent].self) { group in
            for job in jobs {
                let filter = job.filter, relays = job.relays
                group.addTask { await nostr.fetchEvents(filter: filter, from: relays) }
            }
            for await batch in group {
                for e in batch where seen.insert(e.id).inserted {
                    out.append(PodcastDiscoveryEvent(id: e.id, pubkey: e.pubkey, createdAt: e.created_at,
                                                     kind: e.kind, tags: e.tags, content: e.content))
                }
            }
        }
        return out
    }
}
