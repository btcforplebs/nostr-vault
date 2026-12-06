package com.nostrvault.data.podcast

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.FeedOutboxPlan
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.TrustPathService
import com.nostrvault.service.fetchRelayLists
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Finds podcasts through Nostr alone (Audio plan B5): what your follows and
 * Hop 2 list, publish and talk about. No directory, no proxy, no fountain.fm
 * page reads (Logen 2026-11-25); follows plus Hop 2 through the WoT gate
 * (Logen 2026-12-01). The rules live in [PodcastDiscoveryIndex]; this class
 * only asks relays and republishes the result.
 *
 * Relays, following the feed's rule (no relay the owner did not pick or a
 * follow did not list, Logen 2026-11-08):
 * - follows: the owner's read relays plus each follow's NIP-65 write relays,
 *   through the feed's outbox planner ([FeedOutboxPlan]): their lists, podcast
 *   notes, and the zap receipts naming them as booster with `#P` (Fountain
 *   writes those to the booster's own relays, [PodcastBoosts]);
 * - Hop 2: the read relays with no author filter, kept only when the gate
 *   judges the signer inside or one hop out;
 * - NIP-F4 shows someone listed: their own events, from the read relays and
 *   their write relays.
 *
 * Results stay in memory; nothing is written. Apple twin: PodcastDiscovery.swift.
 */
@Singleton
class PodcastDiscovery @Inject constructor(
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val configStore: ConfigStore,
    private val trustPath: TrustPathService,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private val _result = MutableStateFlow(PodcastDiscoveryResult())
    val result: StateFlow<PodcastDiscoveryResult> = _result.asStateFlow()
    private val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    private var lastLoadedAt = 0L
    @Volatile private var index = PodcastDiscoveryIndex()
    private var loadJob: Job? = null
    private var webWatch: Job? = null

    fun loadIfNeeded() {
        if (_isLoading.value) return
        if (lastLoadedAt > 0 && System.currentTimeMillis() - lastLoadedAt < STALE_AFTER_MS) return
        refresh()
    }

    fun refresh() {
        loadJob?.cancel()
        watchWeb()
        _isLoading.value = true
        val follows = feedService.followedPubkeys.value
        val readRelays = configStore.config.value.readRelays
        nostrService.fetchRelayLists(follows)
        val outbox = FeedOutboxPlan.plan(
            follows = follows, writeRelays = nostrService.outboxRelays.value, feedRelays = readRelays,
        )
        loadJob = scope.launch {
            try {
                val next = PodcastDiscoveryIndex()
                val round = firstRound(follows, readRelays, outbox, System.currentTimeMillis() / 1000)
                next.ingest(run(round.map { Query(it.first, it.second) }))
                // NIP-F4 shows people listed: fetch their own metadata + episodes.
                val listed = next.result(feedService.podcastGate()).shows.filter { it.episodes.isEmpty() }.map { it.pubkey }
                if (listed.isNotEmpty()) next.ingest(run(showJobs(listed, readRelays)))
                // Hosts the shows name: their own 10064/10164 decide whether they count (PodcastHostClaims).
                val hosts = next.hostsToCheck()
                if (hosts.isNotEmpty()) {
                    nostrService.fetchRelayLists(hosts)
                    next.ingest(run(hostJobs(hosts, readRelays)))
                }
                if (!isActive) return@launch
                index = next
                rebuild()
                lastLoadedAt = System.currentTimeMillis()
            } finally {
                // A newer refresh owns the spinner once it has replaced this one.
                if (coroutineContext[Job] === loadJob) _isLoading.value = false
            }
        }
    }

    /** Re-judges what was fetched when the web changes (a follow, a block) without asking the relays again. */
    fun rebuild() {
        val gate = feedService.podcastGate()
        val follows = feedService.followedPubkeys.value.toSet()
        _result.value = index.result(gate).copy(boosted = index.boosted(gate, follows))
    }

    private fun watchWeb() {
        if (webWatch != null) return
        // webChanged fires once on collect; the first refresh already judges.
        webWatch = scope.launch { trustPath.webChanged.drop(1).collect { rebuild() } }
    }

    // ---- Relay rounds

    private data class Query(val filter: String, val relays: List<String>)

    private fun showJobs(shows: List<String>, readRelays: List<String>): List<Query> {
        val outbox = nostrService.outboxRelays.value
        val relays = (readRelays + shows.flatMap { outbox[it].orEmpty() }).distinct()
        if (relays.isEmpty()) return emptyList()
        val kinds = listOf(PodcastDiscoveryKind.NATIVE_SHOW, PodcastDiscoveryKind.NATIVE_EPISODE)
        return listOf(Query(filter(kinds, authors = shows.take(AUTHOR_CHUNK), limit = 300), relays))
    }

    private fun hostJobs(hosts: List<String>, readRelays: List<String>): List<Query> {
        val outbox = nostrService.outboxRelays.value
        val relays = (readRelays + hosts.flatMap { outbox[it].orEmpty() }).distinct()
        if (relays.isEmpty()) return emptyList()
        val chunk = hosts.take(AUTHOR_CHUNK)
        return listOf(Query(filter(PodcastHostClaims.OWNER_LIST_KINDS, authors = chunk, limit = chunk.size * 2), relays))
    }

    private suspend fun run(jobs: List<Query>): List<PodcastDiscoveryEvent> = kotlinx.coroutines.coroutineScope {
        val batches = jobs.map { job ->
            async(Dispatchers.IO) {
                runCatching { nostrService.queryRawEvents(listOf(job.filter), job.relays, timeoutMs = QUERY_TIMEOUT_MS) }
                    .getOrDefault(emptyList())
            }
        }.awaitAll()
        val seen = HashSet<String>()
        batches.flatten().mapNotNull { ev ->
            val e = event(ev) ?: return@mapNotNull null
            if (!seen.add(e.id)) return@mapNotNull null
            if (HavenBridge.verifyEvent(ev.toString())) e else null
        }
    }

    companion object {
        /** Results older than this are refetched when the tab opens again. */
        const val STALE_AFTER_MS = 15 * 60 * 1000L
        /** Authors per filter: relays commonly cap a filter near 1,000 keys. */
        const val AUTHOR_CHUNK = 400
        private const val QUERY_TIMEOUT_MS = 8_000L
        val PODCAST_TAG_KINDS = listOf(PodcastId.Episode("").kind, PodcastId.Show("").kind)

        /**
         * The first round of asks as (filter, relays). [outbox]: relay -> follows who write there.
         * Follows' boost receipts: the follow is the uppercase `P` (booster), never the author
         * (the lightning service signs), last [PodcastBoosts.WINDOW_S].
         */
        fun firstRound(
            follows: List<String>,
            readRelays: List<String>,
            outbox: Map<String, List<String>>,
            now: Long,
        ): List<Pair<String, List<String>>> {
            val jobs = mutableListOf<Pair<String, List<String>>>()
            fun forAuthors(authors: List<String>, relays: List<String>) {
                if (relays.isEmpty()) return
                for (chunk in authors.chunked(AUTHOR_CHUNK)) {
                    jobs += filter(PodcastDiscoveryKind.LISTS, authors = chunk, limit = 500) to relays
                    jobs += filter(listOf(PodcastDiscoveryKind.NOTE), authors = chunk, k = PODCAST_TAG_KINDS, limit = 500) to relays
                    jobs += filter(
                        listOf(PodcastDiscoveryKind.RECEIPT), boosters = chunk, k = PODCAST_TAG_KINDS,
                        since = now - PodcastBoosts.WINDOW_S, limit = 500,
                    ) to relays
                }
            }
            forAuthors(follows, readRelays)
            for ((relay, authors) in outbox) forAuthors(authors, listOf(relay))
            // Hop 2: anyone, judged by the gate afterwards.
            if (readRelays.isNotEmpty()) {
                jobs += filter(PodcastDiscoveryKind.LISTS, limit = 300) to readRelays
                jobs += filter(listOf(PodcastDiscoveryKind.NOTE), k = PODCAST_TAG_KINDS, limit = 500) to readRelays
            }
            return jobs
        }

        /** A REQ filter as JSON. [boosters]: the `#P` tag (a zap receipt's sender). */
        fun filter(
            kinds: List<Int>,
            authors: List<String>? = null,
            k: List<String>? = null,
            limit: Int,
            boosters: List<String>? = null,
            since: Long? = null,
        ): String =
            buildString {
                append("{\"kinds\":[").append(kinds.joinToString(",")).append(']')
                if (authors != null) append(",\"authors\":[").append(authors.joinToString(",") { "\"$it\"" }).append(']')
                if (boosters != null) append(",\"#P\":[").append(boosters.joinToString(",") { "\"$it\"" }).append(']')
                if (k != null) append(",\"#k\":[").append(k.joinToString(",") { "\"$it\"" }).append(']')
                if (since != null) append(",\"since\":").append(since)
                append(",\"limit\":").append(limit).append('}')
            }

        /** The fields discovery reads, or null for a malformed event. */
        fun event(ev: JsonObject): PodcastDiscoveryEvent? {
            fun str(k: String) = (ev[k] as? JsonPrimitive)?.contentOrNull
            val tags = (ev["tags"] as? JsonArray)?.map { tag ->
                (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            } ?: return null
            return PodcastDiscoveryEvent(
                id = str("id") ?: return null,
                pubkey = str("pubkey") ?: return null,
                createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null,
                kind = str("kind")?.toIntOrNull() ?: return null,
                tags = tags,
                content = str("content") ?: "",
            )
        }
    }
}
