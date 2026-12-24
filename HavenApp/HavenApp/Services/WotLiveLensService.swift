import Foundation

/// Who on your web is live right now, for the WOT tab's live rings: NIP-53
/// streams (kind 30311, `status live`) from your feed relays, and HiveTalk
/// rooms (kind 30312 from beeswax and relay.hivetalk.org, people from its
/// `/api/list-users`). Read-only: nothing is signed or posted.
///
/// Runs while the WOT tab's globe is on screen (`run`), and asks again on a
/// calm timer.
@MainActor
final class WotLiveLensService: ObservableObject {
    static let shared = WotLiveLensService()

    @Published private(set) var sessions: [WotLiveSession] = []

    /// How often an open lens asks again (Logen: at least 60 s).
    static let refreshEvery: Duration = .seconds(90)
    private static let lookupTimeout: TimeInterval = 10
    /// HiveTalk rooms asked about per round; `list-rooms` is the live list.
    private static let maxRooms = 40

    private var streamEvents: [String: LiveStatusBook.Event] = [:]
    /// The newest 30312 per room name: bounded by the rooms that exist.
    private var roomEvents: [String: LiveStatusBook.Event] = [:]
    private var wot: Set<String> = []

    private init() {}

    /// The session `pubkey` is in, streams first.
    func session(for pubkey: String) -> WotLiveSession? {
        sessions.first { $0.kind == .stream && $0.members.contains(pubkey) }
            ?? sessions.first { $0.members.contains(pubkey) }
    }

    /// Asks now and then every `refreshEvery` until cancelled. `wot` is
    /// everyone on your web, at every hop.
    func run(wot: Set<String>) async {
        self.wot = wot
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: Self.refreshEvery)
        }
        // Off screen or covered: a ring must not come back stale (Tron, #3954).
        stop()
    }

    /// Clears the lens when it turns off.
    func stop() {
        if !sessions.isEmpty { sessions = [] }
    }

    // MARK: - Private

    private func refresh() async {
        let now = Int64(Date().timeIntervalSince1970)
        let since = now - LiveChat.staleAfterSeconds - 60
        // Only the newest round's window is kept: an old event can't be live.
        streamEvents = streamEvents.filter { $0.value.createdAt >= since }
        // Each round asks for the announcements again; a spammer's room
        // names never pile up past one round (Tron, #3950).
        roomEvents.removeAll()
        queryStreams(since: since)
        queryRoomAnnounces()
        // The relay lookups answer within `lookupTimeout`; the rooms to ask
        // about depend on the announcements (closed and private are skipped).
        try? await Task.sleep(for: .seconds(Self.lookupTimeout + 1))
        guard !Task.isCancelled else { return }
        let live = await hiveRooms(announces: WotLiveSessions.announces(Array(roomEvents.values)), now: now)
        guard !Task.isCancelled else { return }
        publish(rooms: live, now: Int64(Date().timeIntervalSince1970))
    }

    private func publish(rooms: [(String, [String])], now: Int64) {
        let blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        let announces = WotLiveSessions.announces(Array(roomEvents.values))
        let roomSessions = rooms.compactMap {
            WotLiveSessions.room($0.0, people: $0.1, announce: announces[$0.0], wot: wot, blocked: blocked)
        }
        let next = WotLiveSessions.streams(Array(streamEvents.values), wot: wot, blocked: blocked, now: now)
            + roomSessions
        if next != sessions { sessions = next }
    }

    private func queryStreams(since: Int64) {
        let filters: [[String: Any]] = [["kinds": [30311], "since": since, "limit": 300]]
        let subId = "lens-\(UUID().uuidString.prefix(8))"
        for url in ConfigService.shared.config.activeFeedRelays.compactMap({ URL(string: $0) }) {
            LookupSocketPool.shared.query(url: url, subId: subId, filters: filters, timeout: Self.lookupTimeout,
                                          onMessage: { [weak self] in self?.take($0, kind: 30311) })
        }
    }

    private func queryRoomAnnounces() {
        let subId = "lens-hive-\(UUID().uuidString.prefix(8))"
        for url in WotLiveSessions.hiveRelays.compactMap({ URL(string: $0) }) {
            LookupSocketPool.shared.query(url: url, subId: subId, filters: [["kinds": [30312], "limit": 300]],
                                          timeout: Self.lookupTimeout,
                                          onMessage: { [weak self] in self?.take($0, kind: 30312) })
        }
    }

    private func take(_ message: String, kind: Int) {
        guard let data = message.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count >= 3, json[0] as? String == "EVENT",
              let event = json[2] as? [String: Any], event["kind"] as? Int == kind,
              let id = event["id"] as? String, let pubkey = event["pubkey"] as? String,
              let createdAt = event["created_at"] as? Int64, let tags = event["tags"] as? [[String]]
        else { return }
        if kind == LiveAnnouncement.kind {
            guard streamEvents[id] == nil, let checked = LiveAnnouncement(event)?.checked() else { return }
            streamEvents[id] = checked
        } else if let room = WotLiveSessions.value("room", tags) {
            if let have = roomEvents[room], have.createdAt >= createdAt { return }
            // Anyone may announce any room, so who signed it says nothing.
            roomEvents[room] = .init(id: id, pubkey: pubkey, createdAt: createdAt, tags: tags, host: pubkey)
        }
    }

    /// Live HiveTalk rooms and the pubkeys in each.
    private func hiveRooms(announces: [String: WotLiveSessions.RoomAnnounce], now: Int64) async -> [(String, [String])] {
        var live: [String] = []
        if let url = URL(string: "list-rooms", relativeTo: WotLiveSessions.hiveAPI), let data = await Self.get(url) {
            live = WotLiveSessions.roomNames(listRooms: data)
        }
        let names = WotLiveSessions.roomsToAsk(live: live, announces: announces, now: now, max: Self.maxRooms)
        var out: [(String, [String])] = []
        for name in names {
            var parts = URLComponents(url: WotLiveSessions.hiveAPI.appendingPathComponent("list-users"),
                                      resolvingAgainstBaseURL: true)
            parts?.queryItems = [URLQueryItem(name: "roomName", value: name)]
            guard let url = parts?.url, let users = await Self.get(url) else { continue }
            let people = WotLiveSessions.pubkeys(listUsers: users)
            if !people.isEmpty { out.append((name, people)) }
        }
        return out
    }

    private static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: lookupTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
