import Foundation

/// The relay half of the Dashboard's zaps pill: which relays are asked, and
/// what is kept from their answers. The rules are `DashboardZaps`; what this
/// asks of the outside world is in `Checks`, so MediaLogicTests can stand in
/// for the relays, the signature check and the zap service lookup.
@MainActor
enum DashboardZapsCounter {
    struct Checks {
        /// Asks `relays`, calling `onAnswered` when one ends its stored events (EOSE).
        var query: (_ filters: [[String: Any]], _ relays: [URL], _ onAnswered: @escaping () -> Void) async -> [[String: Any]]
        /// The event's id and signature are its own.
        var isSigned: ([String: Any]) -> Bool
        /// The same, for the zap request a receipt carries as text.
        var isSignedRequest: (String) -> Bool
        /// The key `payee`'s zap service publishes receipts with; nil when it
        /// could not be asked or names none.
        var publisher: (_ payee: String) async -> String?
        /// `me`'s profile names a lightning address at all.
        var hasZapAddress: @MainActor (_ me: String) -> Bool
    }

    static let limit = 500
    private static let readRelayCap = 6

    /// Zaps to you land in your vault's `/inbox`. Its main address and the
    /// read relays are asked too, as before.
    static func receivedRelays(vault: String, readRelays: [String]) -> [URL] {
        let base = trimmed(vault)
        return urls((base.isEmpty ? [] : [base + "/inbox", base]) + unique(readRelays, cap: readRelayCap))
    }

    /// A receipt for a zap you sent is published where the zap asked: your
    /// read relays, your published relays, and your vault when it is public.
    static func sentRelays(vault: String, readRelays: [String], published: [String]) -> [URL] {
        urls(unique([vault] + readRelays + published, cap: 8))
    }

    /// Zaps to `me` since `since`. "Couldn't check" when no relay answered,
    /// or when there are receipts and your zap service could not be asked;
    /// an empty list only when something answered.
    static func received(me: String, relays: [URL], since: Int, using checks: Checks) async -> DashboardZapSide {
        guard let receipts = await ask(["#p": [me]], relays: relays, since: since, using: checks) else { return .couldntCheck }
        let mine = receipts.filter { $0.payee == me.lowercased() }
        guard !mine.isEmpty else { return .known([]) }
        guard let publisher = await checks.publisher(me) else {
            // No lightning address: nobody can zap you, so these are nobody's.
            return checks.hasZapAddress(me) ? .couldntCheck : .known([])
        }
        return .known(DashboardZaps.received(mine, me: me, publisher: publisher))
    }

    /// Zaps `me` sent that left a public receipt; nil when no relay answered.
    static func sentReceipts(me: String, relays: [URL], since: Int, using checks: Checks) async -> [DashboardZap]? {
        guard let receipts = await ask(["#P": [me]], relays: relays, since: since, using: checks) else { return nil }
        let mine = receipts.filter { $0.sender == me.lowercased() && !$0.isAnonymous }
        var publishers: [String: String] = [:]
        for payee in Set(mine.map(\.payee)) {
            publishers[payee] = await checks.publisher(payee)
        }
        return DashboardZaps.sent(mine, me: me, publishers: publishers)
    }

    private static func ask(_ tag: [String: Any], relays: [URL], since: Int, using checks: Checks) async -> [DashboardZaps.Checked]? {
        guard !relays.isEmpty else { return nil }
        var filter: [String: Any] = ["kinds": [9735], "since": since, "limit": limit]
        filter.merge(tag) { _, new in new }
        var answered = false
        let events = await checks.query([filter], relays, { answered = true })
        guard answered || !events.isEmpty else { return nil }
        return events.filter(checks.isSigned).compactMap {
            DashboardZaps.checked($0, since: since, isSignedRequest: checks.isSignedRequest)
        }
    }

    private static func trimmed(_ relay: String) -> String {
        var relay = relay.trimmingCharacters(in: .whitespacesAndNewlines)
        while relay.hasSuffix("/") { relay.removeLast() }
        return relay
    }

    private static func unique(_ relays: [String], cap: Int) -> [String] {
        var seen = Set<String>()
        return Array(relays.map(trimmed).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(cap))
    }

    private static func urls(_ relays: [String]) -> [URL] {
        var seen = Set<String>()
        return relays.filter { seen.insert($0.lowercased()).inserted }.compactMap(URL.init(string:))
    }
}
