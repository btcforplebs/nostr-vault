package com.nostrvault.service

import com.nostrvault.relay.VerifiedEvents
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.ContactList
import com.nostrvault.data.model.FollowListFilter
import com.nostrvault.data.model.TrustMap
import com.nostrvault.data.model.TrustMapWider
import com.nostrvault.data.model.TrustLinks
import com.nostrvault.data.model.TrustPath
import com.nostrvault.relay.RelayConfiguration
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Finds and caches the Trust Path for an author. Runs only when Event Info or
 * the Web of Trust map opens, never while scrolling: a few follow lists, then
 * the answer is cached for the rest of the session.
 *
 * Port of iOS Services/TrustPathService.swift.
 */
@Singleton
class TrustPathService @Inject constructor(
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val configStore: ConfigStore,
) {
    private val cache = ConcurrentHashMap<String, TrustPath>()
    private val followLists = ConcurrentHashMap<String, List<String>>()

    val me: String get() = configStore.activeAccountHexPubkey.value

    /** Who you follow, as the feed knows it. */
    fun myFollows(): List<String> = feedService.followedPubkeys.value

    /** You, live: the WOT tab draws a new globe when the account switches. */
    val meUpdates: StateFlow<String> get() = configStore.activeAccountHexPubkey

    /** Who you follow, live: the WOT tab's globe keeps up as the list loads or changes. */
    val followUpdates: StateFlow<List<String>> get() = feedService.followedPubkeys

    /** Your trust graph plus your follows; empty until the graph has loaded. */
    fun myTrustGraph(): Set<String> = feedService.relayTabTrustedPubkeys()

    /** The relay's vouches for people past your follows; null on an old cache. */
    fun myVouches(): Map<String, Int>? = feedService.wotVouches.value

    /**
     * The relay's trust graph as it loads. Android reads it from disk off the
     * main thread, so [myTrustGraph] can be empty on a cold start; key on this
     * to pick it up when it lands. iOS reads it from cache synchronously.
     */
    val trustGraphUpdates: StateFlow<Set<String>> get() = feedService.wotPubkeys

    /**
     * Fires when your web changed: a follow, an unfollow, the saved web
     * reloading, an account switch. Once on collect too, so a collector traces
     * straight away. The new values are already readable when it fires.
     */
    val webChanged: Flow<Unit>
        get() = combine(feedService.followedPubkeys, feedService.wotPubkeys, meUpdates) { follows, web, me ->
            Triple(follows.toSet(), web, me)
        }.distinctUntilChanged().map { }

    /** True while your follow list is being fetched. */
    val isLoadingFollows: StateFlow<Boolean> get() = feedService.isLoadingContacts

    /**
     * True once a follow-list load has finished, found or not. Until then an
     * empty follow list means "not in yet", not "follows no one".
     */
    val followsAttempted: StateFlow<Boolean> get() = feedService.hasAttemptedContactLoad

    /** The WOT tab's refresh, step 1: fetch your follow list again. */
    suspend fun refreshFollows() = feedService.refreshContactList()

    /** Step 2: read the relay's trust graph again; [trustGraphUpdates] carries the result. */
    fun reloadTrustGraph() = feedService.loadWotPubkeys()

    suspend fun path(author: String): TrustPath = path(author, me, myFollows(), myTrustGraph())

    /**
     * The same answer seen from someone else: [center]'s follows stand in for
     * yours. The map uses it when you tap a face to re-center on them. With no
     * trust graph for them, "no bridge found" comes back as UNKNOWN.
     */
    suspend fun path(
        author: String,
        center: String,
        follows: List<String>,
        trustGraph: Set<String> = emptySet(),
    ): TrustPath {
        val me = this.me
        // Seen from you, the relay's WoT rebuild already knows who bridges to
        // anyone in your web: no relays to ask.
        if (center == me && author != me) {
            linkedBridges(author, me, follows.toSet())?.let {
                return TrustPath.resolve(author, follows.toSet(), trustGraph, it, exact = true)
            }
        }
        // Someone you follow: no relays to ask. Their bridges only come from the links file above.
        TrustPath.known(author, center, follows.toSet())?.let { return it }
        // The whole follow set and whether the graph is loaded are in the key,
        // so a follow, an unfollow, or the graph arriving gives a fresh answer.
        val key = "$me|$center|$author|${follows.toSet().hashCode()}|${trustGraph.isEmpty()}"
        cache[key]?.let { return it }

        val lists = ArrayList<ContactList>()
        var anyRelayAnswered = author == center || follows.isEmpty()
        if (!anyRelayAnswered) {
            // One relay at a time: a follow list is the whole list (~90 KB for
            // 1,000 follows), so asking every relay at once would download the
            // same lists several times. Stop once enough bridges are known.
            val filters = TrustPath.filters(author, follows)
            val signers = HashSet<String>()
            for (url in publicRelays().take(MAX_RELAYS)) {
                val found = query(filters, url, 5_000L)
                if (found.isNotEmpty()) anyRelayAnswered = true
                for (list in found) {
                    signers += list.pubkey
                    lists += list
                }
                if (signers.size >= TrustPath.LISTS_PER_FILTER) break
            }
        }
        val result = TrustPath.resolve(author, center, follows.toSet(), trustGraph, lists)
        // An empty answer may just be relays timing out, and an account switch
        // mid-query computed against the old follows: retry those next time.
        if ((anyRelayAnswered || result.reach == TrustPath.Reach.FOLLOW) && this.me == me) {
            cache[key] = result
        }
        return result
    }

    /**
     * Bridges to [author] from the relay's `wot_links.json`. null when there
     * is no file (depth below 3, no rebuild yet) or no entry for them.
     */
    private suspend fun linkedBridges(author: String, me: String, follows: Set<String>): List<String>? =
        linksText()?.let { TrustLinks.bridges(it, author, me, follows) }

    /** The relay's `wot_links.json`, or null when there is none. */
    private suspend fun linksText(): String? = withContext(Dispatchers.IO) {
        val dir = configStore.config.value.relayDataDir ?: return@withContext null
        runCatching { File(dir, TrustLinks.FILE_NAME).readText() }.getOrNull()
    }

    // ── Map ──────────────────────────────────────────────────────────

    /**
     * Who [pubkey] follows, from their newest signed follow list (one list,
     * ~90 KB at 1,000 follows). Cached for the session; null when no relay had it.
     */
    suspend fun followList(pubkey: String): List<String>? {
        if (pubkey == me) return myFollows()
        followLists[pubkey]?.let { return it }
        val filter = FollowListFilter(authors = listOf(pubkey), tagged = null, limit = 1)
        val follows = TrustMap.follows(pubkey, query(listOf(filter), listRelays(pubkey), 5_000L)) ?: return null
        followLists[pubkey] = follows
        return follows
    }

    private val widerWebs = ConcurrentHashMap<String, TrustMapWider.WiderWeb>()

    /**
     * Someone else's wider web ([TrustMapWider.web]): the follow lists of a
     * sample of their follows, from the first feed relay and the follow-list
     * index at once. Cached for the session; null when no list came back.
     * iOS `TrustPathService.widerWeb`.
     */
    suspend fun widerWeb(center: String, ring: List<String>): TrustMapWider.WiderWeb? {
        widerWebs[center]?.let { return it }
        val sample = TrustMapWider.sample(ring)
        if (sample.isEmpty()) return null
        // Kept short per filter: some relays refuse a long authors list.
        val filters = sample.chunked(WIDER_CHUNK).map { FollowListFilter(authors = it, tagged = null, limit = it.size) }
        val relays = (publicRelays().take(1) + WIDER_INDEX_RELAY).distinctBy(::relayKey)
        val lists = query(filters, relays, WIDER_TIMEOUT_MS)
        val found = withContext(Dispatchers.Default) { TrustMapWider.web(center, sample, lists) }
        if (found.graph.isEmpty()) return null
        widerWebs[center] = found
        return found
    }

    /**
     * Setup's "Who told you" ranking read: the newest follow list of each of
     * [authors] (the first [ReferrerFollows.LISTS_TO_READ] of them), in one
     * request to damus, primal and purplepag.es, the same reads as iOS
     * `ReferralLookup.suggestions`. Empty when no relay answered.
     */
    suspend fun referralLists(authors: List<String>): Map<String, List<String>> {
        val readers = authors.distinct().take(com.nostrvault.setup.ReferrerFollows.LISTS_TO_READ)
        if (readers.isEmpty()) return emptyMap()
        val filters = readers.chunked(WIDER_CHUNK).map { FollowListFilter(authors = it, tagged = null, limit = it.size) }
        val lists = query(filters, REFERRAL_RELAYS, WIDER_TIMEOUT_MS)
        return lists.filter { it.kind == 3 }.sortedBy { it.createdAt }
            .associate { it.pubkey to com.nostrvault.setup.ReferrerFollows.follows(it.tags) } // newest wins
    }

    /**
     * The people step's topic chips read: the last 30 days of notes (at most
     * 500) and the public interest lists (kind 10015) of [authors], from the
     * same relays as [referralLists]. Their `t` tags make the chips
     * ([com.nostrvault.setup.ReferrerFollows.topics]); many people use no
     * hashtags, so this is often empty. iOS `ReferralLookup.suggestions`.
     */
    suspend fun referralTopicTags(authors: List<String>): List<Pair<String, List<List<String>>>> {
        if (authors.isEmpty()) return emptyList()
        val keys = authors.distinct().joinToString(",") { "\"$it\"" }
        val since = System.currentTimeMillis() / 1000 - 30 * 86_400
        val filters = listOf(
            """{"kinds":[1],"authors":[$keys],"since":$since,"limit":500}""",
            """{"kinds":[10015],"authors":[$keys]}""",
        )
        val events = nostrService.queryRawEvents(filters, REFERRAL_RELAYS, WIDER_TIMEOUT_MS)
        return withContext(Dispatchers.Default) {
            events.filter { VerifiedEvents.verify(it) }.mapNotNull(ContactList::from)
                .filter { it.kind == 1 || it.kind == 10015 }
                .map { it.pubkey to it.tags }
        }
    }

    /**
     * Where one person's follow list is asked for, all at once: the first
     * feed relays, the index relays, and the relays they publish to. The
     * feed relays alone missed lists the profile page found: by default
     * they were primal, nos.lol and nostr.mom, and the last two were down
     * (2026-10-10), while purplepag.es and the person's own relays had it.
     */
    private fun listRelays(pubkey: String): List<String> {
        val outbox = nostrService.outboxRelays.value[pubkey].orEmpty().take(3)
        return (publicRelays().take(MAX_RELAYS) + NostrService.PROFILE_RELAYS + outbox).distinctBy(::relayKey)
    }

    /**
     * One "show everyone" batch: more lists from [follows] that tag the author,
     * skipping signers already [seen]. Empty once relays answered with nothing
     * new; null when none answered at all, so a timeout isn't mistaken for
     * "that's everyone".
     */
    suspend fun moreBridgeLists(author: String, follows: List<String>, seen: Set<String>): List<ContactList>? {
        val filters = TrustMap.nextBatch(author, follows, seen)
        if (filters.isEmpty()) return emptyList()
        val answered = AtomicBoolean(false)
        for (url in publicRelays().take(MAX_RELAYS)) {
            val fresh = query(filters, url, 6_000L, answered).filter { it.pubkey !in seen }
            if (fresh.isNotEmpty()) return fresh
        }
        return if (answered.get()) emptyList() else null
    }

    /** Every follow of yours who follows someone; [complete] false when a relay stopped answering part way. */
    data class AllBridges(val bridges: List<String>, val complete: Boolean)

    /**
     * Every one of your follows who follows [author], for Nuclear unfollow: the relay's
     * `wot_links.json` when it has them (no cap, no round trip), else every batch of follow
     * lists the relays give ([moreBridgeLists]). null when nothing could be checked.
     */
    suspend fun allBridges(author: String): AllBridges? {
        val me = this.me
        val follows = myFollows()
        val followSet = follows.toSet()
        linksText()?.let { text ->
            // Complete only when the rebuild read everyone you follow now (Tron, #2283).
            TrustLinks.bridges(text, author, me, followSet)
                ?.let { return AllBridges(it, complete = TrustLinks.covers(text, followSet - me - author)) }
        }
        val lists = ArrayList<ContactList>()
        val seen = HashSet<String>()
        repeat(MAX_BRIDGE_BATCHES) {
            val more = moreBridgeLists(author, follows, seen)
                ?: return if (lists.isEmpty()) null else AllBridges(TrustPath.allBridges(author, me, followSet, lists), complete = false)
            if (more.isEmpty()) return AllBridges(TrustPath.allBridges(author, me, followSet, lists), complete = true)
            lists += more
            seen += more.map { it.pubkey }
        }
        return AllBridges(TrustPath.allBridges(author, me, followSet, lists), complete = false)
    }

    /**
     * "Look deeper": 3-hop routes, you → a follow → someone → the author. Two
     * requests on one relay, a few MB of follow lists, so only on tap. Null
     * when no relay answered, so it can be tried again.
     */
    suspend fun deeperChains(
        author: String,
        center: String,
        follows: List<String>,
        trustGraph: Set<String>,
    ): List<TrustMap.Chain>? {
        val answered = AtomicBoolean(false)
        for (url in publicRelays().take(MAX_RELAYS)) {
            val seeds = query(listOf(TrustMap.deeperSeedFilter(author)), url, 8_000L, answered)
            if (seeds.isEmpty()) continue
            val via = TrustMap.deeperVia(author, center, follows.toSet(), trustGraph, seeds)
            val filters = TrustMap.deeperLinkFilters(follows.filter { it != author }, via)
            if (filters.isEmpty()) return emptyList()
            val links = query(filters, url, 8_000L)
            return TrustMap.chains(center, follows.toSet(), via, links)
        }
        return if (answered.get()) emptyList() else null
    }

    /**
     * How much you and each person interact ([TrustMap.engagementScores]):
     * your own events from this device's relay, and the ones aimed at you
     * from its inbox. The read relays when the device relay isn't up.
     */
    suspend fun engagement(): Map<String, Int> {
        val me = me
        if (me.isEmpty()) return emptyMap()
        val config = configStore.config.value
        val kinds = TrustMap.ENGAGEMENT_KINDS.joinToString(",")
        val fallback = config.readRelays.ifEmpty { RelayConfiguration.FALLBACK_RELAYS }.take(MAX_RELAYS)
        val outward = config.nostrURL?.let { listOf(it) } ?: fallback
        val inward = config.localInboxURL?.let { listOf(it) } ?: fallback
        val mine = nostrService.queryRawEvents(
            listOf("""{"authors":["$me"],"kinds":[$kinds],"limit":$ENGAGEMENT_LIMIT}"""), outward)
        val toMe = nostrService.queryRawEvents(
            listOf("""{"#p":["$me"],"kinds":[$kinds],"limit":$ENGAGEMENT_LIMIT}"""), inward)
        return withContext(Dispatchers.Default) {
            TrustMap.engagementScores(interactions(mine), interactions(toMe), me)
        }
    }

    /** Signed events as [TrustMap.Interaction]s; one that fails its signature is dropped. */
    private fun interactions(events: List<kotlinx.serialization.json.JsonObject>) = events
        .filter { VerifiedEvents.verify(it) }
        .mapNotNull { e ->
            val pubkey = (e["pubkey"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull
                ?: return@mapNotNull null
            val kind = (e["kind"] as? kotlinx.serialization.json.JsonPrimitive)?.intOrNull
                ?: return@mapNotNull null
            val tags = (e["tags"] as? kotlinx.serialization.json.JsonArray).orEmpty().map { tag ->
                (tag as? kotlinx.serialization.json.JsonArray).orEmpty()
                    .mapNotNull { (it as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull }
            }
            TrustMap.Interaction(pubkey, kind, tags)
        }

    /**
     * Setup's "Who told you" ranking: how much [referrer] and each person
     * interact, the same score as [engagement] (replies, mentions, reposts,
     * reactions and zaps, both ways, [com.nostrvault.setup.ReferrerFollows.talks]),
     * read from the referral relays. Empty when no relay answered.
     */
    suspend fun referralTalks(referrer: String): Map<String, Int> {
        val kinds = TrustMap.ENGAGEMENT_KINDS.joinToString(",")
        val events = nostrService.queryRawEvents(
            listOf(
                """{"authors":["$referrer"],"kinds":[$kinds],"limit":$REFERRAL_TALK_LIMIT}""",
                """{"#p":["$referrer"],"kinds":[$kinds],"limit":$REFERRAL_TALK_LIMIT}""",
                """{"#P":["$referrer"],"kinds":[9735],"limit":$REFERRAL_TALK_LIMIT}""",
            ),
            REFERRAL_RELAYS,
            WIDER_TIMEOUT_MS,
        )
        return withContext(Dispatchers.Default) {
            // The same event from several relays counts once.
            com.nostrvault.setup.ReferrerFollows.talks(
                referrer,
                interactions(events.distinctBy { (it["id"] as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull }),
            )
        }
    }

    /**
     * Setup's "Who told you": who follows [referrer], from up to
     * [com.nostrvault.setup.ReferrerFollows.FOLLOWERS_TO_READ] follow lists
     * that tag them on the referral relays, newest first. Empty when none.
     */
    suspend fun referralFollowers(referrer: String): List<String> {
        val filter = FollowListFilter(authors = null, tagged = listOf(referrer), limit = com.nostrvault.setup.ReferrerFollows.FOLLOWERS_TO_READ)
        return query(listOf(filter), REFERRAL_RELAYS, WIDER_TIMEOUT_MS)
            .filter { it.kind == 3 && it.pubkey != referrer && referrer in com.nostrvault.setup.ReferrerFollows.follows(it.tags) }
            .sortedByDescending { it.createdAt }
            .map { it.pubkey }
            .distinct()
    }

    /** Signed follow lists from one relay. A list that fails its signature is dropped. */
    private suspend fun query(
        filters: List<FollowListFilter>,
        url: String,
        timeoutMs: Long,
        answered: AtomicBoolean? = null,
    ): List<ContactList> = query(filters, listOf(url), timeoutMs, answered)

    private suspend fun query(
        filters: List<FollowListFilter>,
        urls: List<String>,
        timeoutMs: Long,
        answered: AtomicBoolean? = null,
    ): List<ContactList> {
        val events = nostrService.queryRawEvents(
            filters.map { it.toJson() },
            urls,
            timeoutMs,
            onAnswered = answered?.let { flag -> { flag.set(true) } },
        )
        return withContext(Dispatchers.Default) {
            events.filter { VerifiedEvents.verify(it) }.mapNotNull(ContactList::from)
        }
    }

    /**
     * Public relays to ask, in order. Your own relays (this device, the Mac)
     * only keep events from you and your whitelist, so they never hold a
     * follow's list.
     */
    private fun publicRelays(): List<String> {
        val config = configStore.config.value
        val own = setOfNotNull(config.nostrURL, config.macRelayWssURL).map(::relayKey).toSet()
        val urls = config.readRelays.filter { relayKey(it) !in own }
            .ifEmpty { RelayConfiguration.FALLBACK_RELAYS }
        return urls.distinctBy(::relayKey)
    }

    private fun relayKey(url: String) = url.trim().lowercase().trimEnd('/')

    private companion object {
        /** Batches of follow lists asked for at most, a few hundred people's lists in all. */
        const val MAX_BRIDGE_BATCHES = 40
        /** Public relays tried before giving up on finding more bridges. */
        const val MAX_RELAYS = 3
        /** Under the phone relay's 1,000-event cap (Badger), so it is honoured. */
        const val ENGAGEMENT_LIMIT = 1000
        /** Events per filter read to score who the referrer interacts with. */
        const val REFERRAL_TALK_LIMIT = 500
        /** Authors per filter when mapping someone's wider web. */
        const val WIDER_CHUNK = 40
        const val WIDER_TIMEOUT_MS = 10_000L
        /** The follow-list index, asked beside the first feed relay. */
        const val WIDER_INDEX_RELAY = "wss://purplepag.es"
        /** Where setup reads the referrer's follows' lists. */
        val REFERRAL_RELAYS = listOf("wss://primus.nostr1.com", "wss://relay.primal.net", "wss://purplepag.es")
    }
}
