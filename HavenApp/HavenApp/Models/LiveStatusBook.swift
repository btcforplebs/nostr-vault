import Foundation

/// Who is live right now, for the red ring on their profile picture.
///
/// Keeps the newest NIP-53 kind 30311 event per stream address (a stream that
/// has since ended replaces its own live announcement), and answers "is this
/// pubkey hosting a stream that is on air and playable?" A pubkey counts only
/// as the live host (`LiveHost`), never as a guest, the same rule the Live
/// tab uses.
///
/// Pure Foundation so the tests can build it; `LiveStatusService` does the
/// fetching and turns the answer into a `LiveStream`.
struct LiveStatusBook {
    /// An event whose signature was checked (`LiveAnnouncement.checked`).
    struct Event: Equatable {
        let id: String
        let pubkey: String
        let createdAt: Int64
        let tags: [[String]]
        /// Who it shows as live (`LiveHost`).
        let host: String

        var address: String? { LiveStatusBook.address(pubkey: pubkey, tags: tags) }

        /// Following and your web: signed or hosted by one of `people`. A
        /// followed guest does not make the stream theirs.
        func isBy(_ people: Set<String>) -> Bool { people.contains(pubkey) || people.contains(host) }

        /// By, or naming as host, someone blocked.
        func isBlocked(_ blocked: Set<String>) -> Bool {
            isBy(blocked) || blocked.contains(LiveChat.hostPubkey(authorPubkey: pubkey, tags: tags))
        }

        /// The Live tab's test: status live (or missing), not past `ends`,
        /// republished within the hour, and an HLS URL the player can open.
        func isLive(at now: Int64) -> Bool {
            func value(_ name: String) -> String? {
                guard let raw = tags.first(where: { $0.count >= 2 && $0[0] == name })?[1] else { return nil }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            guard LiveChat.playableStreamURL(tags: tags) != nil else { return false }
            return LiveChat.isOnAir(status: value("status"), createdAt: createdAt,
                                    ends: value("ends").flatMap { Int64($0) }, now: now)
        }
    }

    static func address(pubkey: String, tags: [[String]]) -> String? {
        guard let d = tags.first(where: { $0.count >= 2 && $0[0] == "d" })?[1]
                .trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return nil }
        return LiveChat.address(authorPubkey: pubkey, identifier: d)
    }

    /// How long a "not live" answer for a pubkey stands before it is asked
    /// again. Streams start at any time, so this is short.
    static let recheckAfter: TimeInterval = 3 * 60

    private var byAddress: [String: Event] = [:]
    private var askedAt: [String: Date] = [:]

    /// Takes a relay's event in, when it is news and its signature is good.
    /// Returns true when it changed the book.
    mutating func ingest(_ heard: LiveAnnouncement, at now: Int64) -> Bool {
        guard !heard.isStale(at: now), let address = heard.address,
              byAddress[address].map({ $0.createdAt < heard.createdAt }) ?? true,
              let event = heard.checked() else { return false }
        return ingest(event)
    }

    /// Takes an event in. Returns true when it changed the book.
    @discardableResult
    mutating func ingest(_ event: Event) -> Bool {
        guard let address = event.address else { return false }
        if let existing = byAddress[address], existing.createdAt >= event.createdAt { return false }
        byAddress[address] = event
        return true
    }

    /// The newest live stream `pubkey` hosts, if any, blocked people's left out.
    func liveEvent(hostedBy pubkey: String, at now: Int64, blocked: Set<String> = []) -> Event? {
        byAddress.values
            .filter { $0.host == pubkey && $0.isLive(at: now) && !$0.isBlocked(blocked) }
            .max { $0.createdAt < $1.createdAt }
    }

    /// Every pubkey hosting a live stream at `now`, blocked people's left out.
    func liveHosts(at now: Int64, blocked: Set<String> = []) -> Set<String> {
        Set(byAddress.values.filter { $0.isLive(at: now) && !$0.isBlocked(blocked) }.map(\.host))
    }

    /// Of `pubkeys`, the ones not asked about within `recheckAfter`, marked as
    /// asked at `now`.
    mutating func takeDue(_ pubkeys: Set<String>, now: Date) -> [String] {
        let due = pubkeys.filter { key in
            guard let at = askedAt[key] else { return true }
            return now.timeIntervalSince(at) >= Self.recheckAfter
        }.sorted()
        for key in due { askedAt[key] = now }
        return due
    }

    /// Another account has a different block list and follows; start over.
    mutating func reset() {
        byAddress.removeAll()
        askedAt.removeAll()
    }
}
