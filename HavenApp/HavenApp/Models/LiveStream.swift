import Foundation

/// A NIP-53 live event, reduced to what the grid and the player need.
struct LiveStream: Identifiable, Equatable {
    /// The 30311 event's own id, which a zap for this stream tags alongside
    /// the address.
    let eventId: String
    /// Who is streaming: the `p` tag marked Host, else the author. zap.stream
    /// and shosho.live sign every stream with their own service key, so the
    /// author alone names the service (NoGood Radio showed "zap.stream",
    /// 2026-10-08). Shown, zapped, blocked and reported as the streamer.
    let hostPubkey: String
    /// Who signed the event. The address is built from this, so chat and
    /// naddr links point at the event that actually exists.
    let authorPubkey: String
    let identifier: String
    let createdAt: Int64
    let title: String?
    let summary: String?
    let imageURL: URL?
    /// What the tile tries to draw, best first: the live frame, then the
    /// cover art. `imageURL` stays the cover — it is the steadier picture for
    /// the lock screen.
    let previewImageURLs: [URL]
    let streamingURL: URL?
    let status: String?
    /// NIP-53 `ends`: when the host said the stream finished.
    let ends: Int64?
    let participants: Int?
    /// Relays the stream itself says its chat is on (NIP-53 `relays` tag).
    let chatRelays: [String]
    var address: String { LiveChat.address(authorPubkey: authorPubkey, identifier: identifier) }
    var id: String { address }

    /// Shown only when the stream is running AND something can play it.
    ///
    /// Measured 2026-09-05: 478 of 632 events were already `ended` and only 89
    /// carried a streaming tag at all, so without both halves of this test the
    /// grid is mostly gravestones. A missing status with a live URL counts —
    /// 71 events omit status entirely, which is a real bucket, not noise.
    ///
    /// A `live` status alone is not enough: hosts who quit without publishing
    /// `ended` leave it standing, so staleness is part of the test too.
    func isPlayableLive(at now: Int64) -> Bool {
        guard streamingURL != nil else { return false }
        return LiveChat.isOnAir(status: status, createdAt: createdAt, ends: ends, now: now)
    }

    init?(id: String, pubkey: String, createdAt: Int64, tags: [[String]]) {
        func value(_ name: String) -> String? {
            guard let raw = tags.first(where: { $0.count >= 2 && $0[0] == name })?[1] else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        guard let identifier = value("d") else { return nil }
        self.eventId = id
        self.authorPubkey = pubkey
        self.hostPubkey = LiveChat.hostPubkey(authorPubkey: pubkey, tags: tags)
        self.identifier = identifier
        self.createdAt = createdAt
        self.title = value("title")
        self.summary = value("summary")
        self.imageURL = value("image").flatMap { URL(string: $0) }
        self.status = value("status")
        self.ends = value("ends").flatMap { Int64($0) }
        // The whole tag is the list, not just its first value.
        self.chatRelays = (tags.first { $0.count >= 2 && $0[0] == "relays" }?.dropFirst())
            .map { $0.compactMap(LiveChat.normalizedRelay) } ?? []
        self.participants = value("current_participants").flatMap { Int($0) }

        self.previewImageURLs = LiveChat.previewImageURLs(tags: tags)

        // AVPlayer speaks HTTP(S) HLS. The sample also carried rtmp, ftp, a
        // `zapcast:` scheme and plain web pages — none of which it can open,
        // so a tile for one is a tile that can only disappoint.
        self.streamingURL = LiveChat.playableStreamURL(tags: tags)
    }
}
