import Foundation

/// Your space's Live now panel: the streams (NIP-53 kind 30311) of people
/// you follow that are on air right now, newest first. The same rules as the
/// Live tab's Following: the newest event per stream address wins (an ended
/// stream replaces its own live announcement), the signer or the live host
/// (`LiveHost`) must be followed, a block on either or on the host it names
/// hides it, and only a stream that is on air with an HLS URL the player can open counts.
/// The web's twin is `web-vault/src/desktop/space/live-now.js`.
///
/// Pure Foundation so MediaLogicTests covers it; `LiveNowModel` fetches.
enum LiveNow {
    /// The panel's id in the synced layout, shared with the web. Never rename.
    static let panelId = "live-now"
    /// Rows drawn; the rest are a "+N more" line to the Live tab.
    static let maxRows = 5
    /// How often an open panel asks again: streams start at any time.
    static let refreshEvery: TimeInterval = 2 * 60

    /// The checked events in what the relays sent: each heard once, none too
    /// old to be on air.
    static func checked(_ raw: [[String: Any]], now: Int64) -> [LiveStatusBook.Event] {
        var seen = Set<String>()
        return raw.compactMap { raw in
            guard let heard = LiveAnnouncement(raw), !heard.isStale(at: now), !seen.contains(heard.id),
                  let event = heard.checked() else { return nil }
            seen.insert(heard.id)
            return event
        }
    }

    static func pick(_ events: [LiveStatusBook.Event], follows: Set<String>, blocked: Set<String>,
                     now: Int64) -> [LiveStatusBook.Event] {
        var newest: [String: LiveStatusBook.Event] = [:]
        for event in events {
            guard let address = event.address else { continue }
            if let have = newest[address], have.createdAt >= event.createdAt { continue }
            newest[address] = event
        }
        return newest.values
            .filter { event in
                !event.isBlocked(blocked) && event.isBy(follows) && event.isLive(at: now)
            }
            .sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                return ($0.address ?? "") > ($1.address ?? "")
            }
    }

    /// The WOT tab's live button, tapped with nobody on your web live.
    static func nobodyLine(hasLooked: Bool) -> String {
        hasLooked ? "Nobody's live right now" : "Checking who's live…"
    }

    /// The calm line drawn when nobody is live.
    static func emptyLine(followsSomeone: Bool) -> String {
        followsSomeone ? "Nobody you follow is live right now." : "Follow people to see when they go live."
    }
}
