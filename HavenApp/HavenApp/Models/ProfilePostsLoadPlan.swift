import Foundation

/// The rules for loading a profile's posts when the app knows little about
/// the person (most of the WoT): how long each relay and the relay-list
/// lookup get, which relays to try when they publish no relay list, and
/// when an empty result is worth one more try.
enum ProfilePostsLoadPlan {
    /// Each relay of the load gets this long, from when it is opened, to
    /// answer. A relay found late (their write relays, after the kind 10002
    /// lookup) gets the full time too, instead of what was left of one cap
    /// on the whole load.
    static let relayAnswerTimeout: TimeInterval = 8

    /// How long to wait for the kind 10002 lookup. `fetchRelayList` keeps
    /// each connection 5 s after it connects and clears its own in-flight
    /// mark after 10 s, so an answer can come up to then.
    static let relayListTimeout: TimeInterval = 10

    /// Big public relays most people post to, asked when the person has no
    /// relay list with write relays in it.
    /// primus first (the social graph), beside open relays for strangers;
    /// never nos.lol (Logen 2026-11-29).
    static let noRelayListFallback = [
        RelayRequestBudget.primus,
        "wss://relay.primal.net",
        "wss://relay.snort.social",
    ]

    /// The relays to add once the lookup is over: none when live write
    /// relays are known (those are asked already), otherwise the fallback
    /// relays not asked yet. `asked` holds `relayKey`s.
    static func fallbackRelays(writeRelays: [String]?, asked: Set<String>) -> [String] {
        // A list naming only dead relays is as good as none.
        if let writeRelays, writeRelays.contains(where: { !HavenConfig.isDeadRelay($0) }) { return [] }
        return noRelayListFallback.filter { !asked.contains(relayKey($0)) }
    }

    /// The whole load is over with no posts by this person: try once more,
    /// but only when a relay did not finish. Relays drop first connections
    /// and rate-limit bursts often enough that a refusal or a silence is not
    /// proof of an empty profile. When every relay sent EOSE the answer is
    /// complete, and a second load only held "Loading…" (up to about 36 s)
    /// on a profile with no posts.
    static func shouldRetry(postsFound: Int, alreadyRetried: Bool, everyRelayFinished: Bool) -> Bool {
        postsFound == 0 && !alreadyRetried && !everyRelayFinished
    }

    /// Up to three of this person's write relays not asked yet, in the
    /// order their list gives. Dead relays (`HavenConfig.deadRelayHosts`)
    /// are skipped: each one held "Loading…" for the whole answer timeout
    /// on every open, since only the owner's own lists were cleaned of them
    /// (profile load measure 12-07, 3 of 5 people). `asked` holds `relayKey`s.
    static func writeRelaysToAsk(_ writeRelays: [String], asked: Set<String>) -> [String] {
        var seen = asked
        return Array(writeRelays.filter {
            !HavenConfig.isDeadRelay($0) && seen.insert(relayKey($0)).inserted
        }.prefix(3))
    }

    /// The relays an opening load asks: your own relay when it is up, three
    /// of your read relays, then three of this person's write relays. One
    /// socket per relay whatever the spelling ("wss://x" and "wss://x/"
    /// opened two to primal), and no dead relays.
    static func openingRelays(local: String?, readRelays: [String], writeRelays: [String]?) -> [String] {
        var asked = Set<String>()
        var relays: [String] = []
        for relay in ([local].compactMap { $0 } + readRelays.prefix(3))
        where !HavenConfig.isDeadRelay(relay) && asked.insert(relayKey(relay)).inserted {
            relays.append(relay)
        }
        return relays + writeRelaysToAsk(writeRelays ?? [], asked: asked)
    }

    /// "Loading…" can end before every relay has answered: there are posts,
    /// the relay-list lookup is over, and one of this person's own relays
    /// has sent everything it has (EOSE). With none of theirs asked, every
    /// read relay must have answered. The rest keep sending into the open
    /// subscription; only the spinner stops waiting for them. Measured
    /// 12-07: a dead or slow relay held it for the full answer timeout (8 s)
    /// while the posts were on screen within half a second.
    static func canEndEarly(postsFound: Int, lookupPending: Bool, readPending: Int,
                            writeAsked: Int, writeFinished: Int) -> Bool {
        guard postsFound > 0, !lookupPending else { return false }
        return writeAsked == 0 ? readPending == 0 : writeFinished > 0
    }

    /// One spelling per relay, so "wss://x/" and "wss://X" count once.
    static func relayKey(_ url: String) -> String {
        url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }
}
