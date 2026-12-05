import Foundation

/// "Someone else is posting as <show>" (Tron S4). A show key can't be
/// revoked, so the only way the owner learns of a leak is to notice show
/// events none of their devices signed. Every show signature is logged
/// (`ShowPublishLog`, merged across devices through the owner's Vault); any
/// show event of a watched kind that isn't in the log is a suspect. Pure,
/// so tests and the Android twin pin the same cases.
enum ShowTheftAlarm {
    static let watchedKinds: Set<Int> = [0, 54, 10002, 10154]

    struct Seen: Equatable {
        var id: String
        var pubkey: String
        var kind: Int
        var createdAt: Int64
    }

    /// Events `show` signed that this account never signed. `since` is
    /// when this account got the key: older events (a show imported from
    /// another app) aren't suspects.
    static func suspects(_ events: [Seen], show: String, signed: Set<String>, since: Int64) -> [Seen] {
        let show = show.lowercased()
        return events.filter {
            $0.pubkey.lowercased() == show && watchedKinds.contains($0.kind)
                && $0.createdAt >= since && !signed.contains($0.id.lowercased())
        }
    }
}

/// The ids a show key signed on this account's devices, newest last,
/// capped. The log is not secret, but it is shared only through the
/// owner's Vault `/private` (encrypted with the backup), so it can't be
/// read to forge a match.
struct ShowPublishLog: Codable, Equatable {
    static let cap = 2_000

    private(set) var ids: [String] = []

    var set: Set<String> { Set(ids) }

    mutating func add(_ id: String) {
        let k = id.lowercased()
        guard !ids.contains(k) else { return }
        ids.append(k)
        if ids.count > Self.cap { ids.removeFirst(ids.count - Self.cap) }
    }

    /// Another device's log folded in; order kept, newest last.
    mutating func merge(_ other: ShowPublishLog) {
        for id in other.ids { add(id) }
    }
}
