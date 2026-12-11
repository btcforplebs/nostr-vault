import Foundation

/// Which extra relays the Following feed asks, and for whom (the NIP-65
/// outbox model, sized for a phone).
///
/// The feed used to ask only the owner's feed relays, so a follow who never
/// writes to any of them was invisible. Measured 2026-10-04 for an account
/// following 992 people: 56 of the 411 follows with a relay list wrote to
/// none of its 6 feed relays, and 7 of the 9 notes missing from two hours of
/// its feed were on relays it never asked (relay.damus.io alone is a write
/// relay for 241 of those follows).
///
/// Asking every follow's relays would open hundreds of sockets. Instead a
/// greedy cover picks the few relays that reach the most uncovered follows,
/// and each is asked only for the follows it was picked for.
///
/// Most follows publish no relay list at all (581 of those 992). They are
/// reached only through the owner's own read relays: the hidden fallback
/// relay (relay.ditto.pub) is gone, so the feed asks no relay the owner did
/// not pick or a follow did not list (Logen 2026-11-08). `fallbackRelay`
/// stays as a parameter for tests of the mechanism.
///
/// Following asks more than that (Logen 2026-12-10): each follow on **two** of
/// their own relays, at most `followingMaxExtraRelays` extra sockets. One was
/// not enough. A follow counted as reached when any one relay of their list
/// was a feed relay, though their notes lived elsewhere: 334 of 709 listed
/// follows of one account were never asked where they post, and a paid relay
/// they listed held none of their notes. Music and podcasts keep one.
enum FeedOutboxPlan {
    /// Extra sockets the feed may open on top of the feed relays.
    static let maxExtraRelays = 8
    /// Following's cap: each follow on two of their relays needs more.
    static let followingMaxExtraRelays = 20
    /// How many of a follow's own relays Following asks for them.
    static let followingCoverage = 2

    /// Where Following looks for the follows with no relay list when the user
    /// turns it on (`HavenConfig.followingPublicRelays`). The order and the
    /// names match the setting's label: Primal, Snort, btcforplebs.
    static let publicFallbackRelays = ["wss://relay.primal.net", "wss://relay.snort.social", "wss://relay.btcforplebs.com"]

    /// Relays that only keep profiles and relay lists: listing one as a
    /// write relay reaches nobody's notes, so it never counts and is never
    /// picked.
    static let indexOnlyRelays = ["wss://purplepag.es", "wss://user.kindpag.es", "wss://profiles.nostrver.se",
                                  "wss://indexer.coracle.social", "wss://directory.yabu.me"]

    /// What a plan is built from. Equal inputs give the same plan, so a
    /// caller can keep the last plan instead of rebuilding it.
    struct Inputs: Equatable {
        var follows: [String]
        var writeRelays: [String: [String]]
        var feedRelays: [String]
        var unreachableRelays: Set<String>
        /// Asked for the follows with no relay list (the user's choice, off
        /// by default). Empty skips them.
        var fallbackRelays: [String] = []
        var coverage: Int = 1
        var maxExtraRelays: Int = FeedOutboxPlan.maxExtraRelays
    }

    static func plan(_ inputs: Inputs) -> [String: [String]] {
        plan(follows: inputs.follows,
             writeRelays: inputs.writeRelays,
             feedRelays: inputs.feedRelays,
             unreachableRelays: Array(inputs.unreachableRelays),
             fallbackRelays: inputs.fallbackRelays,
             coverage: inputs.coverage,
             maxExtraRelays: inputs.maxExtraRelays)
    }

    /// The follows none of whose write relays is usable: no relay list, or
    /// only private, dead or index-only relays. The feed relays are all that
    /// reach them unless the user turns on the public relays.
    static func unlisted(follows: [String], writeRelays: [String: [String]],
                         unreachableRelays: [String] = []) -> [String] {
        let down = Set((unreachableRelays + indexOnlyRelays).compactMap(normalizedKey))
        return follows.filter { author in
            !(writeRelays[author] ?? []).contains { normalizedKey($0).map { !down.contains($0) } ?? false }
        }
    }

    /// One fallback relay, as music and the tests use it.
    static func plan(follows: [String],
                     writeRelays: [String: [String]],
                     feedRelays: [String],
                     unreachableRelays: [String] = [],
                     fallbackRelay: String?,
                     maxExtraRelays: Int = maxExtraRelays) -> [String: [String]] {
        plan(follows: follows, writeRelays: writeRelays, feedRelays: feedRelays,
             unreachableRelays: unreachableRelays, fallbackRelays: fallbackRelay.map { [$0] } ?? [],
             maxExtraRelays: maxExtraRelays)
    }

    /// - Parameters:
    ///   - follows: the authors the feed shows.
    ///   - writeRelays: each author's NIP-65 write relays, where known.
    ///   - feedRelays: the relays the feed already asks for everyone.
    ///   - unreachableRelays: relays failing or refusing right now. A follow
    ///     whose feed relay is down is not reached by it, and a down relay is
    ///     never picked. `indexOnlyRelays` are always treated as down.
    ///   - fallbackRelays: asked for the follows with no usable relay list;
    ///     empty (the default) skips them. Each takes a slot first.
    ///   - coverage: how many of a follow's relays must be asked for them. A
    ///     feed relay on their list counts as one. With 1, a follow any feed
    ///     relay reaches is skipped.
    /// - Returns: extra relay URL → the follows to ask it for (sorted). With
    ///   coverage 1 each follow appears under one relay only.
    static func plan(follows: [String],
                     writeRelays: [String: [String]],
                     feedRelays: [String],
                     unreachableRelays: [String] = [],
                     fallbackRelays: [String] = [],
                     coverage: Int = 1,
                     maxExtraRelays: Int = maxExtraRelays) -> [String: [String]] {
        let down = Set((unreachableRelays + indexOnlyRelays).compactMap(normalizedKey))
        let asked = Set(feedRelays.compactMap(normalizedKey)).subtracting(down)
        // Follows still short of `coverage`, with the relays that would reach them.
        var candidates: [String: Set<String>] = [:]   // relay key → follows
        var urlForKey: [String: String] = [:]
        var unlisted = Set<String>()
        var needFor: [String: Int] = [:]
        // The same few hundred relay URLs recur across the follows; parse each once.
        var keyForRaw: [String: String?] = [:]
        for author in Set(follows) {
            var seen = Set<String>()
            let usable = (writeRelays[author] ?? []).compactMap { raw -> String? in
                let parsed: String?
                if let known = keyForRaw[raw] {
                    parsed = known
                } else {
                    parsed = normalizedKey(raw)
                    keyForRaw[raw] = parsed
                }
                guard let key = parsed, !down.contains(key), seen.insert(key).inserted else { return nil }
                urlForKey[key] = urlForKey[key] ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return key
            }
            if usable.isEmpty {
                unlisted.insert(author)
                continue
            }
            let need = min(coverage, usable.count) - usable.filter(asked.contains).count
            guard need > 0 else { continue }
            needFor[author] = need
            for key in usable where !asked.contains(key) { candidates[key, default: []].insert(author) }
        }

        // Follows become small ints so a round counts each relay's gain over
        // a flag array. Allocating `authors.subtracting(covered)` for every
        // relay every round cost 2.4 s of main thread in 90 s of feed load on
        // an iPhone 12 mini (2026-10-23): the plan is rebuilt each time a
        // follow's relay list arrives.
        var index: [String: Int] = [:]
        var names: [String] = []
        var need: [Int] = []
        var members: [String: [Int]] = candidates.mapValues { authors in
            authors.map { author in
                if let i = index[author] { return i }
                index[author] = names.count
                names.append(author)
                need.append(needFor[author] ?? 0)
                return names.count - 1
            }
        }

        var plan: [String: [String]] = [:]
        // The fallbacks first: they take a slot only when someone needs them.
        if !unlisted.isEmpty {
            for fallback in fallbackRelays where plan.count < maxExtraRelays {
                guard let key = normalizedKey(fallback), !asked.contains(key), !down.contains(key),
                      !plan.keys.contains(where: { normalizedKey($0) == key }) else { continue }
                urlForKey[key] = fallback
                var taken = unlisted
                // Listed follows the fallback relay reaches are taken there too.
                if let reached = members.removeValue(forKey: key) {
                    for i in reached where need[i] > 0 {
                        need[i] -= 1
                        taken.insert(names[i])
                    }
                }
                plan[fallback] = taken.sorted()
            }
        }
        while plan.count < maxExtraRelays {
            // Most follows still short wins; ties go to the smaller key so
            // the same inputs always pick the same relays.
            var best: (key: String, gain: Int)?
            var spent: [String] = []
            for (key, authors) in members {
                var gain = 0
                for i in authors where need[i] > 0 { gain += 1 }
                guard gain > 0 else {
                    spent.append(key)   // can only shrink, so never again
                    continue
                }
                if best == nil || gain > best!.gain || (gain == best!.gain && key < best!.key) {
                    best = (key, gain)
                }
            }
            for key in spent { members.removeValue(forKey: key) }
            guard let pick = best, let url = urlForKey[pick.key] else { break }
            let authors = members.removeValue(forKey: pick.key) ?? []
            var reached: [String] = []
            for i in authors where need[i] > 0 {
                need[i] -= 1
                reached.append(names[i])
            }
            plan[url] = reached.sorted()
        }
        return plan
    }

    /// `wss://Host/` and `wss://host` are one relay. Only public `wss` relays
    /// qualify: a plain `ws://`, a loopback or LAN address, or an onion host
    /// is somebody else's private setup and cannot be reached from this phone.
    static func normalizedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "wss",
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".onion"), !host.hasSuffix(".local"),
              host != "localhost", !host.hasPrefix("127."), !host.hasPrefix("192.168."),
              !host.hasPrefix("10.") else { return nil }
        var key = "wss://\(host)"
        if let port = url.port { key += ":\(port)" }
        let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        return key + path
    }
}
