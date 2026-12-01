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
class PodcastFeedLoader @Inject constructor() {
    sealed class State {
        data object Loading : State()
        data class Loaded(val feed: PodcastFeed) : State()
        data class Failed(val message: String) : State()
    }

    private val _states = MutableStateFlow<Map<String, State>>(emptyMap())
    val states: StateFlow<Map<String, State>> = _states.asStateFlow()
    private val loadedAt = ConcurrentHashMap<String, Long>()
    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<Unit>>()

    private val client = OkHttpClient.Builder()
        .callTimeout(TIMEOUT_S, TimeUnit.SECONDS)
        .followRedirects(true)
        .build()

    fun state(url: String): State? = _states.value[PodcastSubscription.feedKey(url)]

    fun feed(url: String): PodcastFeed? = (state(url) as? State.Loaded)?.feed

    /** Fetches [url] unless a fresh copy is held ([force] always). */
    suspend fun load(url: String, force: Boolean = false) {
        val key = PodcastSubscription.feedKey(url)
        inFlight[key]?.let { it.await(); return }
        val held = _states.value[key]
        if (!force && held is State.Loaded && System.currentTimeMillis() - (loadedAt[key] ?: 0) < KEEP_FOR_MS) return
        val mine = CompletableDeferred<Unit>()
        inFlight.putIfAbsent(key, mine)?.let { it.await(); return }
        if (held == null || force) set(key, State.Loading)
        try {
            when (val result = fetch(url)) {
                is State.Loaded -> {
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

    private suspend fun fetch(url: String): State = withContext(Dispatchers.IO) {
        val request = runCatching {
            Request.Builder().url(url)
                .header("Accept", "application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5")
                .build()
        }.getOrNull() ?: return@withContext State.Failed("That isn't a web link.")
        try {
            client.newCall(request).execute().use { response ->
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
