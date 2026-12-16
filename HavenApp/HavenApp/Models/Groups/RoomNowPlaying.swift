import Foundation

/// Who is playing music into the voice room now, and what
/// (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md, "Now-playing data message").
///
/// The wire: ONE reliable LiveKit data message on topic `nv.nowplaying`,
/// plain UTF-8 and nothing else, the same house rule as `nostr.reaction`
/// (ReactionWire): the song's link on one line, `nostr:naddr1…` for a Nostr
/// song or an `https://` URL, at most 1024 characters. An empty payload means
/// stopped. The sender is the packet's participant identity (its first 64
/// characters), never the payload. Nothing is stored: the player resends to a
/// newcomer, and a player who leaves is cleared.
///
/// Kept free of SwiftUI and LiveKit so `MediaLogicTests` can compile it.
/// Web: net/room-music.js; Android twin: data/model/RoomNowPlaying.kt.
struct RoomNowPlaying: Equatable, Sendable {
    static let topic = "nv.nowplaying"
    static let maxLink = 1024

    /// What a received packet says.
    enum Wire: Equatable, Sendable {
        case playing(String)
        case stopped
    }

    /// The bytes a link goes out as; an empty link is "stopped". Nil when the
    /// link is neither a `nostr:naddr1` nor an https URL within the limit.
    static func encode(_ link: String) -> Data? {
        if link.isEmpty { return Data() }
        return validLink(link) ? Data(link.utf8) : nil
    }

    /// A received packet, or nil: another topic, over the limit, not UTF-8,
    /// or not one valid link. Nothing is trimmed.
    static func decode(_ data: Data, topic: String) -> Wire? {
        guard topic == Self.topic, data.count <= maxLink else { return nil }
        if data.isEmpty { return .stopped }
        guard let text = String(data: data, encoding: .utf8), validLink(text) else { return nil }
        return .playing(text)
    }

    static func validLink(_ link: String) -> Bool {
        guard !link.isEmpty, link.utf8.count <= maxLink,
              !link.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        if link.hasPrefix("nostr:naddr1") { return naddr(of: link) != nil }
        guard link.hasPrefix("https://"), let url = URL(string: link), url.host?.isEmpty == false else { return false }
        return true
    }

    /// The bare `naddr1…` of a `nostr:` link with a valid checksum, else nil.
    static func naddr(of link: String) -> String? {
        guard link.hasPrefix("nostr:") else { return nil }
        let bare = String(link.dropFirst("nostr:".count))
        guard case .address? = QuoteReference.target(ofBech32: bare) else { return nil }
        return bare
    }

    /// The song's `kind:pubkey:d` address when the link is a Nostr song.
    static func songAddress(of link: String) -> String? {
        guard let bare = naddr(of: link), case .address(let coordinate)? = QuoteReference.target(ofBech32: bare),
              let parts = QuoteReference.parseCoordinate(coordinate),
              NostrTrack.kinds.contains(parts.kind) else { return nil }
        return "\(parts.kind):\(parts.pubkey):\(parts.dTag)"
    }

    // MARK: - Who is playing

    /// One person playing: their pubkey, the link, and when it came (the newest wins).
    struct Entry: Equatable, Sendable {
        let pubkey: String
        let link: String
        let order: Int
    }

    private(set) var entries: [String: Entry] = [:]
    private var counter = 0

    /// A packet from `pubkey`: playing sets their entry, stopped clears it.
    mutating func apply(_ wire: Wire, from pubkey: String) {
        switch wire {
        case .playing(let link):
            counter += 1
            entries[pubkey] = Entry(pubkey: pubkey, link: link, order: counter)
        case .stopped:
            entries[pubkey] = nil
        }
    }

    /// Someone left: whatever they were playing stopped.
    mutating func left(_ pubkey: String) { entries[pubkey] = nil }

    /// Drops everyone no longer in the room (a missed leave).
    mutating func keepOnly(_ pubkeys: Set<String>) {
        entries = entries.filter { pubkeys.contains($0.key) }
    }

    mutating func clear() { entries = [:] }

    /// What the room shows: the newest live entry (two racing: the last to arrive).
    var current: Entry? { entries.values.max { $0.order < $1.order } }

    /// Whether `me` may start music: nobody else's is live.
    func canStart(me: String) -> Bool { entries.keys.allSatisfy { $0 == me } }
}
