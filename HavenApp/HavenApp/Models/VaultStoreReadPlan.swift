import Foundation

/// Which Vault store read a call gets (LogePhone freeze, 2026-12-05).
///
/// Every notify marker, inbox line and sync round used to re-read the whole
/// window from the store: 2,560 rows, 2 MB of JSON, each row decoded again,
/// then a sort of every held event on main. On a busy morning that was a
/// read every few seconds for an hour, the app sat at 1.2 GB and its main
/// thread went silent until Logen force-quit it.
///
/// Now:
/// - a whole read at most once per `wholeFloor` for the same account and
///   events generation (the store's `if_not` still answers "unchanged" when
///   nothing was written), so a note stored late with an older date (Logen
///   11-14) still shows within a minute;
/// - in between, only what is dated since the newest held event, less
///   `slack` for clocks and late relays;
/// - plus the notified events by id, whatever their date, so the note a
///   notification is about shows at once (Logen 11-14);
/// - log triggers wait `settle` and gather their ids into one read, and are
///   not read in the background: the return's read takes them.
struct VaultStoreReadPlan {
    enum Read: Equatable {
        case whole
        case since(Int64)
    }

    static let settle: TimeInterval = 2
    static let wholeFloor: TimeInterval = 60
    static let slack: Int64 = 600
    /// Notified ids asked by id in one read; more wait for the next whole read.
    static let maxIds = 100

    private var lastWhole: (key: String, at: Date)?

    /// The read key: the account and the events generation (a reset or a
    /// switch dropped the rows, so the next read is whole).
    static func key(owner: String, generation: Int) -> String {
        "\(owner.lowercased())|\(generation)"
    }

    /// Whole until this account has a whole answer under `wholeFloor` old and
    /// rows to count from; then a since-read.
    func read(key: String, now: Date, newestHeld: Int64?, answered: Bool) -> Read {
        guard answered, let newest = newestHeld, let last = lastWhole, last.key == key,
              now.timeIntervalSince(last.at) < Self.wholeFloor else { return .whole }
        let nowSeconds = Int64(now.timeIntervalSince1970)
        return .since(max(0, min(newest, nowSeconds) - Self.slack))
    }

    /// A whole read for `key`, asked at `at`, answered (rows or unchanged).
    mutating func wholeAnswered(key: String, at: Date) {
        lastWhole = (key, at)
    }

    mutating func forget() {
        lastWhole = nil
    }

    /// The event ids in NOTIFY marker bodies (`type=…|kind=…|author=…|id=<hex>|…`).
    static func notifiedIds(_ markers: [String]) -> [String] {
        var ids: [String] = []
        for marker in markers {
            for field in marker.split(separator: "|") where field.hasPrefix("id=") {
                let id = field.dropFirst(3).lowercased()
                if id.count == 64, id.allSatisfy(\.isHexDigit), !ids.contains(id) { ids.append(id) }
            }
        }
        return ids
    }

    /// The Vault filters dated from `since` on (a later `since` in a filter wins).
    static func sinceFilters(_ filters: [[String: Any]], since: Int64) -> [[String: Any]] {
        filters.map { filter in
            var f = filter
            let held = (filter["since"] as? Int64) ?? (filter["since"] as? Int).map(Int64.init) ?? 0
            f["since"] = max(held, since)
            return f
        }
    }

    /// The Vault filters narrowed to `ids`, any date: each stream keeps its
    /// own kinds and authors, so an id read never adds what the Vault would
    /// not show.
    static func idFilters(_ filters: [[String: Any]], ids: [String]) -> [[String: Any]] {
        let asked = Array(ids.prefix(maxIds))
        guard !asked.isEmpty else { return [] }
        return filters.map { filter in
            var f = filter
            f.removeValue(forKey: "since")
            f.removeValue(forKey: "until")
            f["ids"] = asked
            f["limit"] = asked.count
            return f
        }
    }
}
