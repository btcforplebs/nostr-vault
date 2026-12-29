import Foundation

/// When each relay last answered a whole DM read, per account and per kind of
/// DM.
///
/// One mark used to cover all of an account's relays, and any relay that
/// finished moved it. A relay signed in to days later, or unreachable
/// meanwhile, was then only asked for the last hours, and its older DMs never
/// loaded (#1744). Now each relay has its own marks, moved only once what it
/// sent was opened too (`DMReadProgress`). No mark means one read with no time
/// window; after that, reads are short again.
///
/// `DMCatchUp`'s mark stays, only to space out automatic fetches.
///
/// Free of app types so `MediaLogicTests` compiles it.
enum DMRelayMark {
    /// Apart, because a relay can serve one and refuse the other.
    /// `sentCopies`: the one-time catch-up, done once it has a mark.
    enum Kind: String, CaseIterable { case wraps, nip04, sentCopies }

    /// Clock drift allowed for.
    static let overlap: Int64 = 3600
    /// NIP-59 backdates a gift wrap by up to 2 days, so one published just
    /// after the mark can be dated that long before it.
    static let wrapBackdate: Int64 = 2 * 24 * 3600

    /// v2: the first marks were also saved for a relay that had only sent its
    /// newest 500, and past gift wraps that wrongly counted as unreadable.
    /// Without a v2 mark each relay is read in full once more.
    private static func key(account: String, _ kind: Kind) -> String {
        "\(DMCatchUp.key(account: account)).relays.v2.\(kind.rawValue)"
    }

    /// 0 when this relay never finished a read for this account.
    static func mark(_ kind: Kind, account: String, relay: String, in defaults: UserDefaults = .standard,
                     now: Int64 = DMCatchUp.now) -> Int64 {
        let marks = defaults.dictionary(forKey: key(account: account, kind)) ?? [:]
        let saved = (marks[DMReadAuth.relayKey(relay)] as? NSNumber)?.int64Value ?? 0
        return DMCatchUp.believable(saved, now: now)
    }

    /// The normal read got to this relay's first message, both kinds. Not the
    /// catch-up (`sentCopies`): it doesn't ask every relay.
    static func isReadInFull(account: String, relay: String, in defaults: UserDefaults = .standard,
                             now: Int64 = DMCatchUp.now) -> Bool {
        [.wraps, .nip04].allSatisfy { mark($0, account: account, relay: relay, in: defaults, now: now) > 0 }
    }

    /// Never moves a mark back, except one from the future.
    static func save(_ time: Int64, _ kind: Kind, account: String, relay: String,
                     in defaults: UserDefaults = .standard, now: Int64 = DMCatchUp.now) {
        guard time > mark(kind, account: account, relay: relay, in: defaults, now: now) else { return }
        write(time, kind, account: account, relay: relay, in: defaults)
    }

    /// Set once an account's old sent copies were read from every relay.
    static func sentCopiesDoneKey(account: String) -> String { "dm.sentCopyBackfill.v3.\(account)" }

    /// The saved messages are lost: every relay is read in full again.
    static func forgetAll(account: String, in defaults: UserDefaults = .standard) {
        for kind in Kind.allCases { defaults.removeObject(forKey: key(account: account, kind)) }
        defaults.removeObject(forKey: DMCatchUp.key(account: account))
        defaults.removeObject(forKey: sentCopiesDoneKey(account: account))
    }

    /// The read that saved `time` turned out not to be answered: back to
    /// where it started from.
    static func undo(_ time: Int64, to previous: Int64, _ kind: Kind, account: String, relay: String,
                     in defaults: UserDefaults = .standard) {
        guard mark(kind, account: account, relay: relay, in: defaults, now: .max) == time else { return }
        write(previous, kind, account: account, relay: relay, in: defaults)
    }

    private static func write(_ time: Int64, _ kind: Kind, account: String, relay: String, in defaults: UserDefaults) {
        guard !account.isEmpty else { return }
        var marks = defaults.dictionary(forKey: key(account: account, kind)) ?? [:]
        marks[DMReadAuth.relayKey(relay)] = time > 0 ? NSNumber(value: time) : nil
        defaults.set(marks, forKey: key(account: account, kind))
    }

    /// Where the next read starts. Nil: no time window.
    static func since(_ kind: Kind, mark: Int64) -> Int64? {
        guard mark > 0 else { return nil }
        return max(0, mark - overlap - (kind == .wraps ? wrapBackdate : 0))
    }
}
