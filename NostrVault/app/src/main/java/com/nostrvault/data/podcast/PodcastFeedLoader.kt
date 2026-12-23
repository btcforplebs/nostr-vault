package com.nostrvault.data.podcast

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Fetches and parses one show's RSS feed on the device (no directory, no
 * proxy: Logen 2026-11-20). Held in memory for half an hour; one fetch in
 * flight per feed serves every row and page asking for it.
 * Apple twin: PodcastFeedLoader.swift.
 */
@Singleton
class PodcastFeedLoader @Inject constructor(
    private val subscriptions: javax.inject.Provider<PodcastSubscriptionStore>,
) {
    sealed class State {
        data object Loading : State()
        data class Loaded(val feed: PodcastFeed) : State()
        data class Failed(val message: String) : State()
    }

    private val _states = MutableStateFlow<Map<String, State>>(emptyMap())
    val states: StateFlow<Map<String, State>> = _states.asStateFlow()
    private val loadedAt = ConcurrentHashMap<String, Long>()
    /**
     * Feeds a stranger's note picked (`publicOnly` loads) whose URL doesn't
     * hash to the GUID they declare. Their `<podcast:guid>` is only the feed's
     * own claim, so GUID lookups ([guidLookupFeeds]) skip them: otherwise any
     * feed could pose as a real show for boost notes (Tron, #3960). By feed key.
     */
    private val claimedGuidOnly: MutableSet<String> = ConcurrentHashMap.newKeySet()
    /**
     * Feeds first loaded `publicOnly` (someone else picked them). Every later
     * load of one stays `publicOnly` until you subscribe, so a show page
     * reopened later doesn't refetch it unguarded (Tron, #3960 follow-up).
     */
    private val strangerPicked: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<Unit>>()

    private val client = OkHttpClient.Builder()
        .callTimeout(TIMEOUT_S, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    fun state(url: String): State? = _states.value[PodcastSubscription.feedKey(url)]

    fun feed(url: String): PodcastFeed? = (state(url) as? State.Loaded)?.feed

    /** Whether [url]'s GUID is only the feed's own claim (see [claimedGuidOnly]). */
    fun claimsGuidOnly(url: String): Boolean = PodcastSubscription.feedKey(url) in claimedGuidOnly

    /** Every feed held that a GUID may be looked up in, by the URL it opens with: all but claim-only ones, unless subscribed. */
    fun guidLookupFeeds(): Map<String, PodcastFeed> {
        val out = sortedMapOf<String, PodcastFeed>()
        for ((key, state) in _states.value) {
            val feed = (state as? State.Loaded)?.feed ?: continue
            val url = feed.feedUrl ?: key
            if (key in claimedGuidOnly && !subscribed(url)) continue
            out[url] = feed
        }
        return out
    }

    private fun subscribed(url: String): Boolean =
        runCatching { subscriptions.get().contains(PodcastSubscription.Feed(url)) }.getOrDefault(false)

    /**
     * Whether a load of [url] must be `publicOnly`: asked for, or first loaded
     * that way and not subscribed to. Records a `publicOnly` ask, unless you
     * already subscribe.
     */
    fun isPublicOnly(url: String, asked: Boolean): Boolean {
        val key = PodcastSubscription.feedKey(url)
        if (subscribed(url)) return false
        if (asked) {
            strangerPicked.add(key)
            return true
        }
        return key in strangerPicked
    }

    /**
     * Fetches [url] unless a fresh copy is held ([force] always). [publicOnly]
     * reads it through [BoostHttp] (public peers only, https never downgraded),
     * for a feed someone else picked: a boost note ([BoostNoteResolver]) or a
     * follow's shelf. It sticks to the feed until you subscribe.
     */
    suspend fun load(url: String, force: Boolean = false, publicOnly: Boolean = false) {
        val key = PodcastSubscription.feedKey(url)
        val guarded = isPublicOnly(url, publicOnly)
        inFlight[key]?.let { it.await(); return }
        val held = _states.value[key]
        if (!force && held is State.Loaded && System.currentTimeMillis() - (loadedAt[key] ?: 0) < KEEP_FOR_MS) return
        val mine = CompletableDeferred<Unit>()
        inFlight.putIfAbsent(key, mine)?.let { it.await(); return }
        if (held == null || force) set(key, State.Loading)
        try {
            when (val result = fetch(url, guarded)) {
                is State.Loaded -> {
                    if (guarded && !result.feed.guidIsBound(url)) claimedGuidOnly.add(key)
                    set(key, result)
                    loadedAt[key] = System.currentTimeMillis()
                }
                // Keep a copy we already had over a failed refresh.
                else -> set(key, if (held is State.Loaded) held else result)
            }
        } finally {
            inFlight.remove(key)
            mine.complete(Unit)
        }
    }

    private fun set(key: String, state: State) = _states.update { it + (key to state) }

    private suspend fun fetch(url: String, publicOnly: Boolean): State = withContext(Dispatchers.IO) {
        val request = runCatching {
            Request.Builder().url(url)
                .header("Accept", "application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5")
                .build()
        }.getOrNull() ?: return@withContext State.Failed("That isn't a web link.")
        try {
            (if (publicOnly) BoostHttp.client else client).newCall(request).execute().use { response ->
                if (!response.isSuccessful) return@withContext State.Failed("The show's server answered ${response.code}.")
                val body = response.body ?: return@withContext State.Failed("That link isn't a podcast feed.")
                val length = body.contentLength()
                if (length > PodcastFeedParser.MAX_FEED_BYTES) return@withContext State.Failed("This feed is too big to read.")
                val data = readCapped(body.byteStream()) ?: return@withContext State.Failed("This feed is too big to read.")
                val feed = PodcastFeedParser.parse(data, url) ?: return@withContext State.Failed("That link isn't a podcast feed.")
                State.Loaded(feed)
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            State.Failed("Couldn't reach the show's server.")
        }
    }

    /** The whole body, or null past the parser's cap (a feed with no length header can't run away). */
    private fun readCapped(input: java.io.InputStream): ByteArray? {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > PodcastFeedParser.MAX_FEED_BYTES) return null
        }
        return out.toByteArray()
    }

    companion object {
        const val KEEP_FOR_MS = 30 * 60 * 1000L
        const val TIMEOUT_S = 20L
    }
}
