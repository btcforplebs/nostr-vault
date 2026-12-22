import Foundation

/// When each relay last answered a whole DM read, per account.
///
/// One mark used to cover all of an account's relays, and any relay that
/// finished moved it. A relay signed in to days later, or unreachable
/// meanwhile, was then only asked for the last hours, and its older DMs never
/// loaded (#1744). Now each relay has its own mark. No mark means one read
/// with no time window; after that, reads are short again.
///
/// `DMCatchUp`'s mark stays, only to space out automatic fetches.
///
/// Free of app types so `MediaLogicTests` compiles it.
enum DMRelayMark {
    /// Clock drift allowed for.
    static let overlap: Int64 = 3600
    /// NIP-59 backdates a gift wrap by up to 2 days, so one published just
    /// after the mark can be dated that long before it.
    static let wrapBackdate: Int64 = 2 * 24 * 3600

    private static func key(account: String) -> String { "\(DMCatchUp.key(account: account)).relays" }

    /// 0 when this relay never finished a read for this account.
    static func mark(account: String, relay: String, in defaults: UserDefaults = .standard) -> Int64 {
        let marks = defaults.dictionary(forKey: key(account: account)) ?? [:]
        return (marks[DMReadAuth.relayKey(relay)] as? NSNumber)?.int64Value ?? 0
    }

    /// Never moves a mark back.
    static func save(_ time: Int64, account: String, relay: String, in defaults: UserDefaults = .standard) {
        guard !account.isEmpty, time > mark(account: account, relay: relay, in: defaults) else { return }
        var marks = defaults.dictionary(forKey: key(account: account)) ?? [:]
        marks[DMReadAuth.relayKey(relay)] = NSNumber(value: time)
        defaults.set(marks, forKey: key(account: account))
    }

    /// Where the next read starts, for kind 4 DMs and for gift wraps. Nil:
    /// no time window.
    static func since(mark: Int64) -> (nip04: Int64, wraps: Int64)? {
        guard mark > 0 else { return nil }
        return (max(0, mark - overlap), max(0, mark - overlap - wrapBackdate))
    }
}

/// One DM read on one relay, done when every REQ it sent got its EOSE. A read
/// that was cut off, refused or too slow is never done.
struct DMRelayRead {
    let startedAt: Int64
    private var unanswered: Set<String>

    init(startedAt: Int64, subIds: [String]) {
        self.startedAt = startedAt
        unanswered = Set(subIds)
    }

    /// True once: this EOSE was the last one waited for.
    mutating func finished(by subId: String) -> Bool {
        unanswered.remove(subId) != nil && unanswered.isEmpty
    }
}
