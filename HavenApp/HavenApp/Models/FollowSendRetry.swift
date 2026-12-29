import Foundation

/// Once a follow is tapped it counts (Logen 2026-12-03 ee12548d: new
/// accounts must reach 5, so reaching 5 has to be reliable). A slow relay
/// never refuses it and the app's own sockets timing out never roll it
/// back: the edit stays on screen and is tried again quietly until a relay
/// takes it. Pure rules here; FeedService+Follow runs them.
/// Android twin: FollowSendRetry.kt (owed).
enum FollowSendRetry {
    /// Wait before try `attempt` (1 = the first retry): 3, 6, 12, 24, then
    /// 30 s for as long as it takes.
    static func delay(attempt: Int) -> TimeInterval {
        let step = max(attempt, 1) - 1
        return min(3 * pow(2, Double(min(step, 10))), 30)
    }

    /// How long a list no relay takes is sent again at the first pace.
    static let fastFor: TimeInterval = 10 * 60
    /// The pace after that (Tod 2026-12-23): about 88 rounds an hour before.
    static let slow: TimeInterval = 15 * 60

    /// Wait before resend `attempt`. `running`: since the tap, Send again or
    /// launch it started with. `checked`: enough relays answered the check;
    /// without that it keeps looking, so it goes out soon after the phone is
    /// back online. `required`: the account hasn't reached 5 follows yet.
    static func resendDelay(attempt: Int, running: TimeInterval, checked: Bool, required: Bool) -> TimeInterval {
        running >= fastFor && checked && !required ? slow : delay(attempt: attempt)
    }

    /// What a follow edit does with the base it found.
    enum Step<Event> {
        /// Sign on this base.
        case sign(ListMerge.EditBase<Event>)
        /// Not known yet: look again after `delay(attempt:)`.
        case wait
        /// Give up with this reason (only for an account that really has no
        /// relay list of its own and isn't New to Nostr's).
        case noRelayList
    }

    /// The step for `base`. `.unknown` (too few of your relays answered in
    /// time) always waits instead of refusing. `.noRelayList` waits for a
    /// key New to Nostr made here (`required`), whose kind 10002 is still on
    /// its way out; any other account has none and is told so.
    static func step<Event>(_ base: ListMerge.EditBase<Event>, required: Bool) -> Step<Event> {
        switch base {
        case .list, .none: return .sign(base)
        case .unknown: return .wait
        case .noRelayList: return required ? .wait : .noRelayList
        }
    }

    /// `editBase` for a key New to Nostr made on this device that hasn't
    /// reached 5 follows yet (FeedGuideRequiredStore): nobody else holds the
    /// key, so when too few relays answered, the newest of the list it
    /// signed here (`held`) and any copy a relay sent is the base. With
    /// neither, it stays unknown (a list was taken somewhere; look again).
    /// A copy dated `ListMerge.maxSkew` or more ahead keeps it unknown.
    static func guideBase<Event>(_ base: ListMerge.EditBase<Event>, required: Bool, lookup: ReplaceableLookup<Event>, held: Event?,
                                 now: Int64 = Int64(Date().timeIntervalSince1970),
                                 createdAt: (Event) -> Int64) -> ListMerge.EditBase<Event> {
        guard required else { return base }
        switch base {
        case .list, .none: return base
        case .unknown, .noRelayList: break
        }
        let copies = [lookup.event, held].compactMap { $0 }
        guard !lookup.ahead, copies.allSatisfy({ createdAt($0) < now + ListMerge.maxSkew }),
              let newest = copies.max(by: { createdAt($0) < createdAt($1) }) else { return base }
        return .list(newest)
    }

    /// Whether a signed list whose broadcast nobody confirmed is sent again:
    /// yes while it is still the newest list signed here for `owner`. A
    /// newer one replaces it and keeps its own retries.
    static func resends(eventId: String, newestSigned: String?) -> Bool {
        newestSigned == eventId
    }
}
