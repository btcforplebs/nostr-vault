import Foundation

/// One person's lists from the engine's directory; nil = they published no
/// event of that kind, empty = a published empty list. Pure, so
/// MediaLogicTests compiles it.
struct EngineRelayLists: Equatable {
    let write: [String]?
    let read: [String]?
    let dm: [String]?
    /// The 10002's and the 10050's created_at (0: none held). Not used to
    /// adopt an own account's list: these lists are the directory's filtered
    /// copy (no .onion/.fips/IP relays), so own accounts keep the signed
    /// event from `fetchRelayList` (Tron #3555 M1).
    var createdAt: Int64 = 0
    var dmCreatedAt: Int64 = 0

    /// RelayListsForC's {pubkey: {write, read, dm, created_at, dm_created_at}};
    /// nil for an error answer.
    static func parse(_ text: String) -> [String: EngineRelayLists]? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        if o["error"] is String { return nil }
        var out: [String: EngineRelayLists] = [:]
        for (pk, v) in o {
            guard let l = v as? [String: Any] else { continue }
            out[pk] = EngineRelayLists(write: l["write"] as? [String], read: l["read"] as? [String], dm: l["dm"] as? [String],
                                       createdAt: (l["created_at"] as? NSNumber)?.int64Value ?? 0,
                                       dmCreatedAt: (l["dm_created_at"] as? NSNumber)?.int64Value ?? 0)
        }
        return out
    }
}

/// What `relayListsFor`'s `done` hands back. true means "every list asked
/// for is filed now, nothing else is still on its way", so a DM send may pick
/// relays without waiting. Anything still coming by another road makes it
/// false: an own account's socket lookup (the directory doesn't take those),
/// or a person another screen's lookup already has in flight.
enum RelayListsSettled {
    /// - ownPending: own accounts whose lists were missing and went to the socket lookup.
    /// - missing: other people whose lists were missing.
    /// - asked: of those, the ones this call asked the engine for (the rest were in flight).
    /// - engineFiled: the engine answered and its lists were filed (ignored when `asked` is 0).
    static func done(ownPending: Int, missing: Int, asked: Int, engineFiled: Bool) -> Bool {
        if ownPending > 0 || asked < missing { return false }
        return asked == 0 || engineFiled
    }
}

/// The DM send's wait for a recipient's lists: one deadline for the whole
/// send (4 s, the old lookup's cap), whatever the engine is doing.
enum DMRelayWait {
    static let cap: TimeInterval = 4

    /// Seconds left before `deadline`, never negative.
    static func remaining(until deadline: Date, now: Date = Date()) -> TimeInterval {
        max(0, deadline.timeIntervalSince(now))
    }
}
