import Foundation

/// What the WOT tab's live rings know between rounds (`WotLiveLensService`):
/// the newest event of each stream and who was last seen in each HiveTalk
/// room. Kept while the tab is away, and on disk between launches, so live
/// people show at once. Time still ends them: a stream by `LiveChat.isOnAir`,
/// a room by `roomFresh`.
///
/// Pure Foundation so MediaLogicTests covers it.
struct WotLiveBook: Codable, Equatable {
    /// Saved as the relay sent it, content and signature too, and checked
    /// again when read back: the file proves nothing by itself.
    struct Stream: Codable, Equatable {
        let event: LiveStatusBook.Event
        private let heard: LiveAnnouncement

        init?(_ heard: LiveAnnouncement) {
            guard let event = heard.checked() else { return nil }
            (self.event, self.heard) = (event, heard)
        }

        init(from decoder: Decoder) throws {
            guard let stream = Stream(try LiveAnnouncement(from: decoder)) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad signature"))
            }
            self = stream
        }

        func encode(to encoder: Encoder) throws { try heard.encode(to: encoder) }
    }

    struct Room: Codable, Equatable {
        /// Keys or key prefixes, as HiveTalk lists them.
        let people: [String]
        let seenAt: Int64
    }

    /// How long a room stands with no new answer from HiveTalk.
    static let roomFresh: Int64 = 10 * 60
    /// A little past `LiveChat.staleAfterSeconds`: what a round asks for.
    static func since(_ now: Int64) -> Int64 { now - LiveChat.staleAfterSeconds - 60 }

    /// Newest event per stream address, ended ones too: an ended event must
    /// win over an older live one from a slower relay.
    private(set) var streams: [String: Stream] = [:]
    private(set) var rooms: [String: Room] = [:]
    /// Streams some relay sent this round.
    private var heard: Set<String> = []

    private enum CodingKeys: String, CodingKey { case streams, rooms }

    init() {}

    /// A saved stream that can't be checked (builds before 156 kept no
    /// signature) drops out until a relay sends it again; the rest stays.
    init(from decoder: Decoder) throws {
        struct Saved: Decodable {
            let stream: Stream?
            init(from decoder: Decoder) throws { stream = try? Stream(from: decoder) }
        }
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try saved.decode([String: Room].self, forKey: .rooms)
        for stream in try saved.decode([String: Saved].self, forKey: .streams).values.compactMap(\.stream) {
            if let address = stream.event.address { streams[address] = stream }
        }
    }

    // MARK: Streams

    /// A new round of asking: what can no longer be on air goes.
    mutating func beginRound(now: Int64) {
        heard = []
        streams = streams.filter { $0.value.event.createdAt >= Self.since(now) }
        rooms = rooms.filter { $0.value.seenAt >= now - Self.roomFresh }
    }

    /// Takes a relay's stream event in, when it is news and its signature is
    /// good, and returns it. What is no news is never checked: that costs far more.
    @discardableResult
    mutating func take(_ sent: LiveAnnouncement, now: Int64) -> LiveStatusBook.Event? {
        guard let address = sent.address, sent.createdAt <= now + 600, !sent.isStale(at: now) else { return nil }
        if let have = streams[address], have.event.createdAt >= sent.createdAt {
            heard.insert(address)
            return nil
        }
        guard let stream = Stream(sent) else { return nil }
        heard.insert(address)
        streams[address] = stream
        return stream.event
    }

    /// The round is over. When every relay answered in full, a stream none of
    /// them has any more is gone; else a relay that failed may still have it.
    mutating func endRound(everyRelayAnswered: Bool) {
        guard everyRelayAnswered else { return }
        streams = streams.filter { heard.contains($0.key) }
    }

    /// Everything known, for `WotLiveSessions.streams` to judge.
    var streamEvents: [LiveStatusBook.Event] { streams.values.map(\.event) }

    /// The streams on air now whose host is on `web`: asked for by name each
    /// round, so a busy relay's newest 300 can't push them out.
    func onAir(web: Set<String>, now: Int64) -> [String: Stream] {
        streams.filter { _, stream in
            let event = stream.event
            func value(_ name: String) -> String? { event.tags.first { $0.count >= 2 && $0[0] == name }?[1] }
            return value("status") == "live" && web.contains(event.host)
                && LiveChat.isOnAir(status: "live", createdAt: event.createdAt,
                                    ends: value("ends").flatMap { Int64($0) }, now: now)
        }
    }

    // MARK: Rooms

    /// HiveTalk's answer for one room; nobody in it takes it out.
    mutating func setRoom(_ name: String, people: [String], now: Int64) {
        rooms[name] = people.isEmpty ? nil : Room(people: people, seenAt: now)
    }

    /// HiveTalk's list came in: a room that isn't on it is over.
    mutating func keepRooms(_ names: Set<String>) {
        rooms = rooms.filter { names.contains($0.key) }
    }

    /// Rooms to show, fullest first.
    func freshRooms(now: Int64) -> [(name: String, people: [String])] {
        rooms.filter { $0.value.seenAt >= now - Self.roomFresh }
            .sorted { ($1.value.people.count, $0.key) < ($0.value.people.count, $1.key) }
            .map { ($0.key, $0.value.people) }
    }

    // MARK: Disk

    /// What is worth saving: who on `web` is on air, and the rooms.
    func toSave(web: Set<String>, now: Int64) -> WotLiveBook {
        var out = WotLiveBook()
        out.streams = onAir(web: web, now: now)
        out.rooms = rooms.filter { $0.value.seenAt >= now - Self.roomFresh }
        return out
    }
}
