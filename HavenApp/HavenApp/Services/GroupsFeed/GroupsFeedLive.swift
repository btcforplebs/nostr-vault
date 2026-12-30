import Foundation

/// Who is live from the relay the Groups feed is on. The announcements come
/// in on the feed's own connection; an event saying "live" proves nothing,
/// so each stream's address is asked before it shows (`RelayPageChecks.plays`).
@MainActor
final class GroupsFeedLive: ObservableObject {
    static let shared = GroupsFeedLive()

    @Published private(set) var live: [LiveStream] = []
    /// The relay's list was read and checked.
    @Published private(set) var checked = false

    private var relay = ""
    private var streams: [LiveStream] = []
    private var listed = false
    private var check: Task<Void, Never>?

    /// The feed moved to `relay`.
    func follow(_ relay: String) {
        guard relay != self.relay else { return }
        self.relay = relay
        check?.cancel()
        streams = []
        listed = false
        checked = false
        if !live.isEmpty { live = [] }
    }

    func heard(_ event: [String: Any], on address: String) {
        guard address == relay, let id = event["id"] as? String, let pubkey = event["pubkey"] as? String,
              let at = event["created_at"] as? Int64, let tags = event["tags"] as? [[String]],
              let stream = LiveStream(id: id, pubkey: pubkey, createdAt: at, tags: tags) else { return }
        streams.removeAll { $0.address == stream.address && $0.createdAt < stream.createdAt }
        streams.append(stream)
        // After the stored ones: a stream that starts or ends while you look.
        if listed { recheck() }
    }

    func listed(on address: String) {
        guard address == relay else { return }
        listed = true
        recheck()
    }

    func recheck() {
        guard listed else { return }
        let found = RelayServiceRules.liveCandidates(streams, relayURL: relay,
                                                     blocked: ConfigService.shared.activeAccountBlockedHexPubkeys)
        check?.cancel()
        let relay = relay
        check = Task { [weak self] in
            var playing: [LiveStream] = []
            if !found.isEmpty, await RelayPageChecks.allows(relay) {
                for stream in found.prefix(10) where await RelayPageChecks.plays(stream) { playing.append(stream) }
            }
            guard let self, !Task.isCancelled else { return }
            if self.live != playing { self.live = playing }
            if !self.checked { self.checked = true }
        }
    }

    func forgetForReset() { follow("") }
}
