import Foundation

/// What is kept about someone's saved message relay list (kind 10050), beside
/// the list itself (`dm_relay_lists.json`, which keeps its old shape).
struct DMRelayListStamp: Codable, Equatable {
    /// The signed list's own created_at. nil: saved before dates were kept,
    /// or filed by the engine's directory, which hands back no date.
    var listDate: Int64?
    /// When a lookup of their 10050 last got an answer (Unix seconds).
    var checkedAt: TimeInterval?
    /// The relays a saved list without a date named, kept when the first
    /// dated list replaced it: tried too if the new ones all fail (rule 5).
    var before: [String]?
}

/// Messages go to a contact's newest message relays (issue 4529). A saved
/// list used to be used for good, with no age check and no lookup, so a
/// contact who moved relays never got the message. The rules, the same on
/// every platform (PLANS/NV_DM_RELAY_REFRESH_2026_12_31.md):
/// 1. Before a send, a list last checked over 24 hours ago (or never) is
///    looked up first, for 3 seconds at most.
/// 2. When every relay fails, it is looked up once more, past every cache,
///    and the same signed message goes to the relays not tried yet.
/// 4. The newest signed list wins by its own date; an older copy (an index
///    relay can still serve one) never replaces a newer saved list.
/// 5. A saved list without a date gives way to the newest one found, and
///    its relays are tried too if the new ones fail.
enum DMRelayRefresh {
    /// A saved list is looked up again before a send once its last check is this old.
    static let maxAge: TimeInterval = 24 * 3600
    /// The longest a send waits for that lookup (rule 1).
    static let wait: TimeInterval = 3
    /// The longest the lookup after every relay failed may take (rule 2).
    static let retryWait: TimeInterval = 6
    /// Asked beside your own relays and theirs: the two index relays the
    /// engine's directory asks.
    static let indexRelays = ["wss://purplepag.es", "wss://user.kindpag.es"]

    /// Rule 1. `checkedAt` nil: never looked up with a date (an older saved
    /// file, or a list the engine filed). A check dated ahead of `now` (the
    /// clock was moved back) counts as old.
    static func needsLookup(checkedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard let checkedAt else { return true }
        return now - checkedAt >= maxAge || checkedAt > now
    }

    /// Rule 6: only a lookup that a relay answered, or that found a list,
    /// renews the check time. No answer at all (offline) leaves it.
    static func renewsCheck(found: Bool, answered: Int) -> Bool { found || answered > 0 }

    /// Rules 4 and 5: whether a signed list dated `date` replaces the saved
    /// one. A saved list with no date always gives way. The same date with
    /// other relays is the signed list over a stale file.
    static func adopts(date: Int64, relays: [String], heldDate: Int64?, held: [String]?) -> Bool {
        guard let heldDate else { return true }
        if date != heldDate { return date > heldDate }
        return relays != (held ?? [])
    }

    /// The stamp after a signed list dated `date` was filed over `held`.
    /// The check time is not touched here (rule 6).
    static func stamp(_ stamp: DMRelayListStamp?, filing date: Int64, relays: [String], over held: [String]?) -> DMRelayListStamp {
        var out = stamp ?? DMRelayListStamp()
        if out.listDate == nil {
            // Rule 5: the undated list's relays stay as a last resort.
            let old = (held ?? []).filter { !relays.contains($0) }
            out.before = old.isEmpty ? nil : old
        } else if let was = out.listDate, date > was {
            out.before = nil
        }
        out.listDate = date
        return out
    }

    /// Rule 2: where the same signed message goes after every relay failed:
    /// the relays of the list held now, then an undated list's old ones
    /// (rule 5), without those already `tried`. Their relays only, at most
    /// `DMSendRelays.max` (`DMSendRelays.theirs`).
    static func untried(list: [String], before: [String], tried: [String]) -> [String] {
        DMSendRelays.theirs(list + before, besides: tried)
    }
}
