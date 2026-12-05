import Foundation

/// zap.stream's daily turn (LAUNCH-2). The live rings and the feed
/// dashboard's live count both ran at launch and both asked zap.stream every
/// time; now whichever looks first on a given day asks it, and the rest of
/// the day's lookups use the user's relays. The Live tab, which the user
/// opens, still always asks it.
enum LiveStreamRelayTurn {
    private static let key = "liveRingStreamRelayAskedAt"

    /// Whether this lookup asks zap.stream. Taking the turn records it.
    @MainActor
    static func take(now: Date = Date()) -> Bool {
        let last = UserDefaults.standard.object(forKey: key) as? Date
        guard RelayRequestBudget.asksStreamRelay(lastAsked: last, now: now) else { return false }
        UserDefaults.standard.set(now, forKey: key)
        return true
    }
}
