package com.nostrvault.service

import java.net.URI

/**
 * Which extra relays the Following feed asks, and for whom (the NIP-65
 * outbox model, sized for a phone). Port of iOS `FeedOutboxPlan` (#227).
 *
 * The feed used to ask only the owner's feed relays, so a follow who never
 * writes to any of them was invisible. Measured 2026-10-04 (iOS) for an
 * account following 992 people: 56 of the 411 follows with a relay list wrote
 * to none of its 6 feed relays, and 7 of the 9 notes missing from two hours of
 * its feed were on relays it never asked.
 *
 * Asking every follow's relays would open hundreds of sockets. Instead a
 * greedy cover picks the few relays that reach the most uncovered follows,
 * and each is asked only for the follows it was picked for.
 *
 * Most follows publish no relay list at all (581 of those 992). By default
 * they are reached only through the owner's own read relays: the hidden
 * fallback relay (relay.ditto.pub) is gone (Logen 2026-11-08). Since
 * 2026-12-10 the user can choose to also ask [PUBLIC_FALLBACK_RELAYS] for
 * them. Same as iOS and web.
 */
object FeedOutboxPlan {
    /**
     * Extra sockets the feed may open on top of the feed relays. Was 8: for
     * an account following 1,066 people, 24 follows with a relay list fell
     * outside 8 (Tara 2026-12-10, RESEARCH/NV_FOLLOWING_GAPS_ANDROID_2026_12_10.md).
     */
    const val MAX_EXTRA_RELAYS = 20

    /**
     * How many of a follow's own write relays the feed asks. One was not
     * enough: a follow's notes are often missing from one of their relays
     * (BitcoinNews had 0 of 12 notes on the two relays its list names first).
     * A feed relay the follow writes to counts as one of them.
     */
    const val RELAYS_PER_FOLLOW = 2

    /**
     * Asked for follows with no usable relay list, only when the user turns
     * it on (Settings › Feed, or the one-time Following card). Off by default:
     * Logen took the hidden fallback out on 2026-11-08 and made it a choice
     * on 2026-12-10. Same three as iOS and web.
     */
    val PUBLIC_FALLBACK_RELAYS = listOf(
        "wss://relay.primal.net",
        "wss://relay.snort.social",
        "wss://relay.btcforplebs.com",
    )

    /**
     * What a plan is built from. Equal inputs give the same plan, so a caller
     * can keep the last plan instead of rebuilding it. iOS `FeedOutboxPlan.Inputs`.
     */
    data class Inputs(
        val follows: List<String>,
        val writeRelays: Map<String, List<String>>,
        val feedRelays: List<String>,
        val unreachableRelays: Set<String>,
        val fallbackRelays: List<String> = emptyList(),
    )

    fun plan(inputs: Inputs): Map<String, List<String>> = plan(
        follows = inputs.follows,
        writeRelays = inputs.writeRelays,
        feedRelays = inputs.feedRelays,
        unreachableRelays = inputs.unreachableRelays,
        fallbackRelays = inputs.fallbackRelays,
    )

    /** Follows with no usable write relay (none listed, or only private ones). */
    fun unlisted(follows: Collection<String>, writeRelays: Map<String, List<String>>): List<String> =
        follows.filter { author -> (writeRelays[author] ?: emptyList()).none { normalizedKey(it) != null } }

    /**
     * @param follows the authors the feed shows.
     * @param writeRelays each author's NIP-65 write relays, where known.
     * @param feedRelays the relays the feed already asks for everyone.
     * @param unreachableRelays relays failing right now. A follow whose only
     *   feed relay is down is not reached by it, and a down relay is never picked.
     * @param fallbackRelays asked for the follows with no usable relay list
     *   (the public relays, when the user turned them on); empty skips them.
     * @return extra relay URL → the follows to ask it for (sorted). Each follow
     *   appears under up to [perFollow] relays, fewer when feed relays they
     *   write to already make up the count.
     */
    fun plan(
        follows: Collection<String>,
        writeRelays: Map<String, List<String>>,
        feedRelays: Collection<String>,
        unreachableRelays: Collection<String> = emptyList(),
        fallbackRelays: List<String> = emptyList(),
        maxExtraRelays: Int = MAX_EXTRA_RELAYS,
        perFollow: Int = RELAYS_PER_FOLLOW,
    ): Map<String, List<String>> {
        val down = unreachableRelays.mapNotNull(::normalizedKey).toSet()
        val asked = feedRelays.mapNotNull(::normalizedKey).toSet() - down
        // Relay key → the follows it would reach that still need one more relay.
        val candidates = HashMap<String, MutableSet<String>>()
        val urlForKey = HashMap<String, String>()
        val need = HashMap<String, Int>()
        val unlisted = HashSet<String>()
        for (author in follows.toSet()) {
            val usable = (writeRelays[author] ?: emptyList()).mapNotNull { raw ->
                val key = normalizedKey(raw)?.takeIf { it !in down } ?: return@mapNotNull null
                urlForKey.getOrPut(key) { raw.trim() }
                key
            }.distinct()
            if (usable.isEmpty()) {
                unlisted.add(author)
                continue
            }
            val missing = perFollow - usable.count { it in asked }
            if (missing <= 0) continue
            need[author] = missing
            for (key in usable) if (key !in asked) candidates.getOrPut(key) { HashSet() }.add(author)
        }

        val plan = LinkedHashMap<String, List<String>>()
        fun take(key: String, url: String, extra: Collection<String> = emptyList()) {
            val reached = (candidates.remove(key) ?: emptySet()).filter { (need[it] ?: 0) > 0 }
            reached.forEach { need[it] = (need[it] ?: 1) - 1 }
            plan[url] = (extra + reached).distinct().sorted()
        }
        // The fallbacks first: they take slots only when someone needs them.
        if (unlisted.isNotEmpty()) {
            for (raw in fallbackRelays) {
                if (plan.size >= maxExtraRelays) break
                val key = normalizedKey(raw) ?: continue
                if (key in asked || key in down || plan.containsKey(urlForKey[key] ?: raw)) continue
                urlForKey[key] = raw
                // Listed follows the fallback reaches are counted there too.
                take(key, raw, unlisted)
            }
        }
        while (plan.size < maxExtraRelays) {
            // Most follows still short of their count wins; ties go to the
            // smaller key so the same inputs always pick the same relays.
            var bestKey: String? = null
            var bestGain = 0
            for ((key, authors) in candidates) {
                val gain = authors.count { (need[it] ?: 0) > 0 }
                if (gain == 0) continue
                if (bestKey == null || gain > bestGain || (gain == bestGain && key < bestKey)) {
                    bestKey = key
                    bestGain = gain
                }
            }
            val pick = bestKey ?: break
            take(pick, urlForKey[pick] ?: break)
        }
        return plan
    }

    /**
     * `wss://Host/` and `wss://host` are one relay. Only public `wss` relays
     * qualify: a plain `ws://`, a loopback or LAN address, or an onion host is
     * somebody else's private setup and cannot be reached from this phone.
     */
    fun normalizedKey(raw: String): String? {
        val uri = try {
            URI(raw.trim())
        } catch (_: Exception) {
            return null
        }
        if (uri.scheme?.lowercase() != "wss") return null
        val host = uri.host?.lowercase() ?: return null
        if ("." !in host || host.endsWith(".onion") || host.endsWith(".local") ||
            host == "localhost" || host.startsWith("127.") || host.startsWith("192.168.") ||
            host.startsWith("10.")
        ) return null
        val port = if (uri.port != -1) ":${uri.port}" else ""
        val path = (uri.path ?: "").removeSuffix("/")
        return "wss://$host$port$path"
    }
}
