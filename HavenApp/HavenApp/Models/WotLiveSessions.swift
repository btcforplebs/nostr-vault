import Foundation

/// One live session the WOT tab's Live lens draws: a NIP-53 stream (red) or
/// a HiveTalk room (purple), with the people in it who are on your web.
struct WotLiveSession: Identifiable, Equatable {
    enum Kind: Equatable { case room, stream }

    let id: String
    let kind: Kind
    let title: String
    /// "HiveTalk" for a room; the stream's service (its link's host) or "Live".
    let source: String
    /// On your web only, host first for a stream.
    var members: [String]
    /// Everyone in it, web or not (the card's "N here").
    let headcount: Int
    /// A room's HiveTalk page; a stream's web page when it has no HLS URL.
    let link: URL?
    /// A stream the app's player can open.
    let stream: LiveStream?
    /// Members matched only by a short key prefix (Honey's list-users): a
    /// prefix can be ground, so their card says "Maybe in this room".
    var unconfirmed: Set<String> = []
}

/// Pure parsing and matching for the Live lens (`WotLiveLensService` fetches).
enum WotLiveSessions {
    /// HiveTalk's relay and API (https://relay.hivetalk.org/llms.txt).
    /// Honey (honey.hivetalk.org) announces its rooms on beeswax; the older
    /// relay still carries some (Logen, 2026-12-19).
    static let hiveRelays = ["wss://beeswax.hivetalk.org", "wss://relay.hivetalk.org"]
    static let hiveAPI = URL(string: "https://relay.hivetalk.org/api/")!
    /// The only hosts a room's Join may open. A 30312's `service` tag is
    /// anyone's to write (any author can announce any room name), so a page
    /// on another host is never opened under a HiveTalk label (Tron, #3950).
    static let hiveHosts: Set<String> = ["honey.hivetalk.org"]

    /// The web page a room opens on when its 30312 has no usable `service` tag.
    static func hiveRoomPage(_ name: String) -> URL? {
        name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            .flatMap { URL(string: "https://honey.hivetalk.org/meet/\($0)") }
    }

    // MARK: Streams (NIP-53 kind 30311)

    /// Live streams whose host is on `wot`: the newest event per address,
    /// `status live`, not stale (`LiveChat.isOnAir`). The host is who counts as
    /// live (`LiveHost`), and a guest is a member only with their own proof. A
    /// stream by, or naming as host, someone you blocked shows nobody.
    static func streams(_ events: [LiveStatusBook.Event], wot: Set<String>, blocked: Set<String>,
                        now: Int64) -> [WotLiveSession] {
        var newest: [String: LiveStatusBook.Event] = [:]
        for event in events {
            guard let address = event.address else { continue }
            if let have = newest[address], have.createdAt >= event.createdAt { continue }
            newest[address] = event
        }
        // Last started first. Hosts announce again every minute, so the event's
        // own time would keep swapping the rows.
        func started(_ event: LiveStatusBook.Event) -> Int64 {
            value("starts", event.tags).flatMap { Int64($0) } ?? 0
        }
        return newest.values.sorted {
            (started($0), $0.address ?? "") > (started($1), $1.address ?? "")
        }.compactMap { event in
            guard value("status", event.tags) == "live",
                  LiveChat.isOnAir(status: "live", createdAt: event.createdAt,
                                   ends: value("ends", event.tags).flatMap { Int64($0) }, now: now),
                  wot.contains(event.host), !event.isBlocked(blocked) else { return nil }
            var people = [event.host]
            for tag in event.tags where tag.count >= 2 && tag[0] == "p" && isHex(tag[1]) && !people.contains(tag[1]) {
                people.append(tag[1])
            }
            let guests = people.dropFirst().filter { wot.contains($0) && !blocked.contains($0) }
            let proven = LiveHost.provenGuests(guests, signer: event.pubkey, tags: event.tags)
            let members = [event.host] + guests.filter(proven.contains)
            guard let address = event.address else { return nil }
            let stream = LiveStream(event)
            let page = value("streaming", event.tags).flatMap(URL.init(string:)).flatMap(webPage)
                ?? NostrWebLink.liveStream(authorPubkey: event.pubkey, identifier: stream?.identifier ?? "")?.url
            return WotLiveSession(id: address, kind: .stream,
                                  title: value("title", event.tags) ?? "Live stream",
                                  source: page?.host?.replacingOccurrences(of: "www.", with: "") ?? "Live",
                                  members: members, headcount: people.count, link: page,
                                  stream: stream?.streamingURL == nil ? nil : stream)
        }
    }

    // MARK: Rooms (HiveTalk)

    /// A room's 30312 announcement: its title and page.
    struct RoomAnnounce: Equatable {
        let title: String
        let page: URL?
        /// `open`, `closed`, `private`… as the 30312 says.
        var status: String? = nil
        var createdAt: Int64 = 0

        /// Closed and private rooms are never shown.
        var isHidden: Bool { ["closed", "private"].contains(status?.lowercased() ?? "") }
    }

    /// Rooms worth asking `/api/list-users` about: the ones `list-rooms`
    /// says are running, then rooms announced open within `recent`, newest
    /// first. An announced room whose newest 30312 is closed or private is
    /// skipped, but a room `list-rooms` reports running is always asked
    /// about: anyone can post a 30312, so `status` must not hide a live room
    /// (Tron, #3954).
    static func roomsToAsk(live: [String], announces: [String: RoomAnnounce], now: Int64,
                           recent: Int64 = 24 * 60 * 60, max: Int) -> [String] {
        let announced = announces.filter { !$0.value.isHidden && $0.value.createdAt >= now - recent }
            .sorted { $0.value.createdAt > $1.value.createdAt }.map(\.key)
        var seen = Set<String>()
        return (live + announced).filter { seen.insert($0).inserted }.prefix(max).map { $0 }
    }

    /// Room name to announcement, newest 30312 per room.
    static func announces(_ events: [LiveStatusBook.Event]) -> [String: RoomAnnounce] {
        var out: [String: (Int64, RoomAnnounce)] = [:]
        for event in events {
            guard let room = value("room", event.tags) else { continue }
            if let have = out[room], have.0 >= event.createdAt { continue }
            let page = value("service", event.tags).flatMap(URL.init(string:)).flatMap(hivePage)
            out[room] = (event.createdAt, RoomAnnounce(title: value("summary", event.tags) ?? room, page: page,
                                                       status: value("status", event.tags),
                                                       createdAt: event.createdAt))
        }
        return out.mapValues(\.1)
    }

    /// Names of the rooms `/api/list-rooms` says are running now.
    static func roomNames(listRooms data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows = (json as? [Any]) ?? ((json as? [String: Any])?["rooms"] as? [Any]) ?? []
        return rows.compactMap { row in
            if let name = row as? String { return name }
            guard let obj = row as? [String: Any] else { return nil }
            return (obj["name"] ?? obj["roomName"] ?? obj["room_name"]) as? String
        }.filter { !$0.isEmpty && !$0.hasPrefix("hw_") }
    }

    /// A room's people from `/api/list-users`: a full hex key when a row has
    /// one (a `pubkey` attribute, metadata, or an npub), else the identity's
    /// hex pubkey prefix. Honey's rows carry only that prefix, the first 8
    /// hex characters (`{"identity":"3d189911"}`, checked 2026-12-19).
    /// Guests whose identity is a plain name are skipped.
    static func pubkeys(listUsers data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rows = (json as? [Any]) ?? ((json as? [String: Any]).flatMap { $0["participants"] ?? $0["users"] } as? [Any]) ?? []
        var out: [String] = []
        for row in rows {
            guard let obj = row as? [String: Any] else { continue }
            var candidates: [Any?] = [obj["pubkey"], (obj["attributes"] as? [String: Any])?["pubkey"]]
            if let meta = obj["metadata"] as? String, let d = meta.data(using: .utf8),
               let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                candidates += [m["pubkey"], m["npub"]]
            }
            candidates.append(obj["identity"])
            let key = candidates.lazy.compactMap({ ($0 as? String).flatMap(hexKey) }).first
                ?? (obj["identity"] as? String).flatMap(hexPrefix)
            if let key, !out.contains(key) {
                out.append(key)
            }
        }
        return out
    }

    /// A room with at least one person on `wot`. A prefix counts only when
    /// exactly one person on your web has it.
    static func room(_ name: String, people: [String], announce: RoomAnnounce?, wot: PrefixIndex,
                     blocked: Set<String>) -> WotLiveSession? {
        var members: [String] = []
        var unconfirmed = Set<String>()
        for id in people {
            guard let key = wot.resolve(id), !blocked.contains(key), !members.contains(key) else { continue }
            members.append(key)
            if id.count < 64 { unconfirmed.insert(key) }
        }
        guard !members.isEmpty else { return nil }
        return WotLiveSession(id: "hive:" + name, kind: .room, title: name, source: "HiveTalk",
                              members: members, headcount: people.count,
                              link: announce?.page ?? hiveRoomPage(name), stream: nil, unconfirmed: unconfirmed)
    }

    // MARK: Helpers

    /// Your web by the first 8 characters of each key, built once per web: a
    /// room's prefixes would else each walk tens of thousands of keys.
    struct PrefixIndex {
        private let keys: [Substring: [String]]

        init(_ wot: Set<String>) { keys = Dictionary(grouping: wot) { $0.prefix(8) } }

        /// The full key `id` stands for: itself, or the one key with that
        /// prefix. Nil when none or several match.
        func resolve(_ id: String) -> String? {
            let found = (keys[id.prefix(8)] ?? []).filter { $0.hasPrefix(id) }
            return found.count == 1 ? found[0] : nil
        }
    }

    /// An 8-to-63 character lowercase hex pubkey prefix.
    static func hexPrefix(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8..<64).contains(t.count), t.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return t
    }

    static func value(_ name: String, _ tags: [[String]]) -> String? {
        guard let raw = tags.first(where: { $0.count >= 2 && $0[0] == name })?[1] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isHex(_ s: String) -> Bool {
        s.count == 64 && s.allSatisfy { $0.isHexDigit }
    }

    static func hexKey(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isHex(t) { return t }
        if t.hasPrefix("npub1") { return Bech32.decode(t)?.hexString }
        return nil
    }

    /// A `service` URL only when it is https on a HiveTalk host.
    static func hivePage(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              hiveHosts.contains(host) else { return nil }
        return url
    }

    /// Only an http(s) page is opened in Safari.
    static func webPage(_ url: URL) -> URL? {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? url : nil
    }
}
