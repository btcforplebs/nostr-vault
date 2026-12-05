import Foundation

/// Looks for events a show key signed that none of this account's devices
/// did (Tron S4). Reads the show's 0/54/10002/10154 from the read relays
/// and the show's write relays, and checks them against the publish log
/// (this device's, merged with the other devices' through the backup).
/// Read-only: nothing is published. Android twin
/// `service/podcast/ShowTheftWatch.kt`.
@MainActor
final class ShowTheftWatch: ObservableObject {
    static let shared = ShowTheftWatch()

    /// Suspect events per show.
    @Published private(set) var suspects: [String: [ShowTheftAlarm.Seen]] = [:]

    private init() {}

    func check(show: String) async {
        let show = show.lowercased()
        guard let since = ShowPublishLogStore.ownedSince(show) else { return }
        let read = ConfigService.shared.config.readRelays
        FeedService.shared.requestRelayLists(for: [show])
        let relays = Array(Set(read + (NostrService.shared.outboxRelays[show] ?? [])))
        guard !relays.isEmpty else { return }
        let filter: [String: Any] = ["kinds": Array(ShowTheftAlarm.watchedKinds), "authors": [show],
                                     "since": since, "limit": 200]
        let events = await NostrService.shared.fetchEvents(filter: filter, from: relays)
        let seen = events.map { ShowTheftAlarm.Seen(id: $0.id, pubkey: $0.pubkey, kind: $0.kind, createdAt: $0.created_at) }
        suspects[show] = ShowTheftAlarm.suspects(seen, show: show, signed: ShowPublishLogStore.log(show).set, since: since)
    }
}
