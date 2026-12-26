import Foundation

/// Who on your web is live right now, for the WOT tab's live rings and its
/// live button: NIP-53 streams (kind 30311, `status live`) from your feed
/// relays, and HiveTalk rooms (people from its `/api/list-users`, kind 30312
/// from beeswax and relay.hivetalk.org). Read-only: nothing is signed or posted.
///
/// Runs while the WOT tab's globe is on screen (`run`), and asks again on a
/// calm timer. Who was live is shown at once (`WotLiveBook`), and each answer
/// as it comes in: nothing waits for the slowest relay or room.
@MainActor
final class WotLiveLensService: ObservableObject {
    static let shared = WotLiveLensService()

    @Published private(set) var sessions: [WotLiveSession] = []
    /// A round has ended, so an empty list means nobody is live.
    @Published private(set) var hasLooked = false

    /// What the live button and its list say with nobody live.
    var emptyLine: String { LiveNow.nobodyLine(hasLooked: hasLooked) }

    /// How often an open globe asks again (Logen: at least 60 s).
    static let refreshEvery: Duration = .seconds(90)
    private static let lookupTimeout: TimeInterval = 10
    /// HiveTalk rooms asked about per round; `list-rooms` is the live list.
    private static let maxRooms = 40
    /// How many of them at once.
    private static let roomsAtOnce = 6
    /// Streams asked for by name each round (`WotLiveBook.onAir`).
    private static let maxNamed = 50

    private var book: WotLiveBook
    /// The newest 30312 per room name this round: a spammer's names never
    /// pile up past one round (Tron, #3950).
    private var roomEvents: [String: LiveStatusBook.Event] = [:]
    private var announces: [String: WotLiveSessions.RoomAnnounce] = [:]
    private var web: Set<String> = []
    private var webIndex: WotLiveSessions.PrefixIndex?
    private var publishing: Task<Void, Never>?

    private init() { book = Self.load() }

    /// The session `pubkey` is in, streams first.
    func session(for pubkey: String) -> WotLiveSession? {
        sessions.first { $0.kind == .stream && $0.members.contains(pubkey) }
            ?? sessions.first { $0.members.contains(pubkey) }
    }

    /// Everyone on your web, at every hop. It grows as your follows and your
    /// desktop Vault's ranking load: whoever is live in it shows right then.
    func setWeb(_ next: Set<String>) {
        guard next != web else { return }
        web = next
        webIndex = nil
        publish()
    }

    /// Shows who was live, asks now, and then every `refreshEvery` until
    /// cancelled. What it found stays for the next time: `publish` drops what
    /// has gone stale since.
    func run() async {
        publish()
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: Self.refreshEvery)
        }
    }

    // MARK: - A round

    private static var now: Int64 { Int64(Date().timeIntervalSince1970) }

    private func refresh() async {
        book.beginRound(now: Self.now)
        roomEvents = [:]
        async let streams = askStreams()
        async let announced = ask(WotLiveSessions.hiveRelays, name: "lens-hive",
                                  filters: [["kinds": [30312], "limit": 300]], kind: 30312)
        // The rooms HiveTalk says are running, without waiting for the relays.
        let listed = await Self.roomList()
        let running = Array((listed ?? []).prefix(Self.maxRooms))
        await askRooms(running)
        // Then the ones only announced; closed and private are skipped.
        _ = await announced
        guard !Task.isCancelled else { return }
        announces = WotLiveSessions.announces(Array(roomEvents.values))
        let all = WotLiveSessions.roomsToAsk(live: running, announces: announces, now: Self.now, max: Self.maxRooms)
        await askRooms(all.filter { !running.contains($0) })
        let everyRelayAnswered = await streams
        // Cut short (the tab went away): no answer isn't "not live".
        guard !Task.isCancelled else { return }
        if listed != nil { book.keepRooms(Set(all)) }
        book.endRound(everyRelayAnswered: everyRelayAnswered)
        publish()
        if !hasLooked { hasLooked = true }
        save()
    }

    private func askStreams() async -> Bool {
        let now = Self.now
        var filters: [[String: Any]] = [["kinds": [30311], "since": WotLiveBook.since(now), "limit": 300]]
        let known = book.onAir(web: web, now: now).values.prefix(Self.maxNamed).compactMap { stream in
            stream.event.tags.first { $0.count >= 2 && $0[0] == "d" }.map { (stream.event.pubkey, $0[1]) }
        }
        if !known.isEmpty {
            filters.append(["kinds": [30311], "authors": Array(Set(known.map(\.0))), "#d": Array(Set(known.map(\.1)))])
        }
        return await ask(ConfigService.shared.config.activeFeedRelays, name: "lens", filters: filters, kind: 30311)
    }

    /// Asks each relay once; true when every one sent all it has.
    private func ask(_ relays: [String], name: String, filters: [[String: Any]], kind: Int) async -> Bool {
        var seen = Set<String>()
        let urls = relays.compactMap { URL(string: $0) }.filter { seen.insert(LookupSocketPool.relayKey($0)).inserted }
        guard !urls.isEmpty else { return false }
        let subId = "\(name)-\(UUID().uuidString.prefix(8))"
        return await withCheckedContinuation { done in
            var left = urls.count, all = true
            for url in urls {
                LookupSocketPool.shared.query(url: url, subId: subId, filters: filters, timeout: Self.lookupTimeout,
                                              onMessage: { [weak self] in self?.take($0, kind: kind) },
                                              onEnd: { outcome in
                                                  if outcome != .eose { all = false }
                                                  left -= 1
                                                  if left == 0 { done.resume(returning: all) }
                                              })
            }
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
            guard let heard = LiveAnnouncement(event), let news = book.take(heard, now: Self.now) else { return }
            if web.contains(news.host) { publishSoon() }
        } else if let room = WotLiveSessions.value("room", tags) {
            if let have = roomEvents[room], have.createdAt >= createdAt { return }
            // Anyone may announce any room, so who signed it says nothing.
            roomEvents[room] = .init(id: id, pubkey: pubkey, createdAt: createdAt, tags: tags, host: pubkey)
        }
    }

    /// Who is in each room, a few rooms at a time; each shows as it answers.
    private func askRooms(_ names: [String]) async {
        await withTaskGroup(of: (String, [String]?).self) { group in
            var waiting = names.makeIterator()
            for name in names.prefix(Self.roomsAtOnce) {
                _ = waiting.next()
                group.addTask { (name, await Self.people(in: name)) }
            }
            for await (name, people) in group {
                guard !Task.isCancelled else { continue }
                // No answer keeps who was there, until `WotLiveBook.roomFresh`.
                if let people {
                    book.setRoom(name, people: people, now: Self.now)
                    publishSoon()
                }
                if let next = waiting.next() { group.addTask { (next, await Self.people(in: next)) } }
            }
        }
    }

    // MARK: - Showing

    /// Answers come in bursts: one update for each.
    private func publishSoon() {
        guard publishing == nil else { return }
        publishing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.publishing = nil
            self?.publish()
        }
    }

    private func publish() {
        let now = Self.now
        let blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        let rooms = book.freshRooms(now: now)
        var next = WotLiveSessions.streams(book.streamEvents, wot: web, blocked: blocked, now: now)
        if !rooms.isEmpty {
            let index = webIndex ?? WotLiveSessions.PrefixIndex(web)
            webIndex = index
            next += rooms.compactMap {
                WotLiveSessions.room($0.name, people: $0.people, announce: announces[$0.name], wot: index, blocked: blocked)
            }
        }
        guard next != sessions else { return }
        sessions = next
        // Their names and pictures, so a ring never waits on initials.
        NostrService.shared.fetchMissingProfiles(for: Array(Set(next.flatMap(\.members))))
    }

    // MARK: - Disk

    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appendingPathComponent("wot_live.json")

    private static func load() -> WotLiveBook {
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(WotLiveBook.self, from: data) else { return WotLiveBook() }
        return saved
    }

    /// Small: only who on your web is on air, and the rooms.
    private func save() {
        guard let file = Self.file else { return }
        let saved = book.toSave(web: web, now: Self.now)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: - HiveTalk

    /// Rooms running now; nil when HiveTalk didn't answer.
    private static func roomList() async -> [String]? {
        guard let url = URL(string: "list-rooms", relativeTo: WotLiveSessions.hiveAPI) else { return nil }
        return await get(url).map(WotLiveSessions.roomNames(listRooms:))
    }

    /// Who is in `room`; nil when HiveTalk didn't answer.
    private static func people(in room: String) async -> [String]? {
        var parts = URLComponents(url: WotLiveSessions.hiveAPI.appendingPathComponent("list-users"),
                                  resolvingAgainstBaseURL: true)
        parts?.queryItems = [URLQueryItem(name: "roomName", value: room)]
        guard let url = parts?.url else { return nil }
        return await get(url).map(WotLiveSessions.pubkeys(listUsers:))
    }

    private static func get(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: lookupTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
