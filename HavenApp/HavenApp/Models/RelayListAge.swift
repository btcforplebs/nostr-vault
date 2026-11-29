import Foundation

/// When someone's cached kind 10002 is asked for again. A list moves when
/// its owner changes relays, and a cached copy used to be kept forever, so
/// outbox reads and inbox sends kept going to relays they had left
/// (RESEARCH/NV_OUTBOX_MODEL_PLAN_2026_11_29.md §1a, §3). Twin of
/// RelayListAge.kt.
enum RelayListAge {
    /// A held list is asked for again once it is this old.
    static let maxAge: TimeInterval = 24 * 3600

    /// - `hasList`: a list is cached for this person.
    /// - `checkedAt`: when a copy of their list last arrived (nil: never
    ///   this install, e.g. loaded from an older cache).
    /// - `askedAt`: when this session last asked for it.
    /// No list: asked once per session, as before. A held list: asked when
    /// the last copy is `maxAge` old, and not again until `maxAge` after
    /// that ask (a list nobody serves any more isn't asked for every load).
    static func needsFetch(hasList: Bool, checkedAt: TimeInterval?, askedAt: TimeInterval?, now: TimeInterval) -> Bool {
        guard hasList else { return askedAt == nil }
        if let checkedAt, now - checkedAt < maxAge { return false }
        if let askedAt, now - askedAt < maxAge { return false }
        return true
    }
}
