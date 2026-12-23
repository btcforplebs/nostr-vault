package com.nostrvault.data.podcast

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import okhttp3.Request
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Finds the episode a boost note ([BoostNote]) is about, on the device, in two
 * steps so scrolling stays light (Tron, #3960):
 * 1. [prepare] (on screen): a feed already held whose GUID can be trusted
 *    ([PodcastFeedLoader.guidLookupFeeds]), else the note's web page, read for
 *    the feed it names (`<link rel="alternate">`) and its `og:image`. No feed is
 *    downloaded yet, and Podcast Index is never asked while scrolling (#3974).
 * 2. [play] (on tap): the feed is loaded and the item found. When the page names
 *    no feed (Boost Me Bitch, Fountain) or there is no page, the feed Podcast
 *    Index files under the note's show GUID ([PodcastIndexClient], when the
 *    build has a key) is used instead.
 * The feed must carry the note's show GUID ([BoostNote.isShow]). The page and
 * the feed are both picked by whoever wrote the note, so both go through
 * [BoostHttp] (public peers only). Answers are kept in memory.
 * Apple twin: BoostNoteResolver.swift.
 */
@Singleton
class BoostNoteResolver @Inject constructor(
    private val loader: PodcastFeedLoader,
) {
    /** What the note's page names, before the feed is read. */
    data class PageLink(val feedUrl: String, val artworkUrl: String?)

    sealed class State {
        /** Reading the page, or (after a tap) the feed. */
        data object Resolving : State()
        /** The page names a feed; Play reads it. */
        data class Page(val link: PageLink) : State()
        /** No feed from the page; Play asks Podcast Index by the show GUID. */
        data object IndexOnTap : State()
        data class Found(val episode: PodcastEpisodeRef) : State()
        data object NotFound : State()
    }

    private val _states = MutableStateFlow<Map<BoostNote, State>>(emptyMap())
    val states: StateFlow<Map<BoostNote, State>> = _states.asStateFlow()
    private val inFlight = ConcurrentHashMap<BoostNote, CompletableDeferred<Unit>>()

    fun state(boost: BoostNote): State? = _states.value[boost]

    /** Whether the found episode's feed GUID is only its own claim: the row then names the feed's host. */
    fun claimsGuidOnly(ref: PodcastEpisodeRef): Boolean =
        (ref.show as? PodcastShowRef.Feed)?.let { loader.claimsGuidOnly(it.url) } ?: false

    /** Step 1, for a row on screen. Without [network], only feeds already held are searched, and a miss is not remembered. */
    suspend fun prepare(boost: BoostNote, network: Boolean) {
        inFlight[boost]?.let { it.await(); return }
        if (state(boost) != null) return
        held(boost)?.let { set(boost, State.Found(it)); return }
        if (!network) return
        run(boost) {
            val page = boost.pageUrl
            val link = if (page != null) pageLink(page) else null
            when {
                link != null -> State.Page(link)
                canAskIndex(boost) -> State.IndexOnTap
                else -> State.NotFound
            }
        }
    }

    /** Step 2, on tap: the episode, reading the page first if step 1 hasn't. */
    suspend fun play(boost: BoostNote): PodcastEpisodeRef? {
        inFlight[boost]?.await()
        val now = state(boost)
        if (now == null || now == State.Resolving) prepare(boost, network = true)
        when (val s = state(boost)) {
            is State.Found -> return s.episode
            is State.Page -> run(boost) { read(s.link, boost) }
            State.IndexOnTap -> run(boost) {
                val link = indexLink(boost)
                if (link == null) {
                    // A failed call (not a reply) leaves Play able to ask again.
                    if (PodcastIndexClient.answered(boost.showGuid.orEmpty())) State.NotFound else State.IndexOnTap
                } else {
                    read(link, boost)
                }
            }
            else -> return null
        }
        return (state(boost) as? State.Found)?.episode
    }

    private suspend fun run(boost: BoostNote, work: suspend () -> State) {
        val mine = CompletableDeferred<Unit>()
        inFlight.putIfAbsent(boost, mine)?.let { it.await(); return }
        set(boost, State.Resolving)
        try {
            set(boost, runCatching { work() }.getOrElse { e ->
                if (e is kotlinx.coroutines.CancellationException) { _states.update { it - boost }; throw e }
                State.NotFound
            })
        } finally {
            inFlight.remove(boost)
            mine.complete(Unit)
        }
    }

    private fun set(boost: BoostNote, state: State) = _states.update { it + (boost to state) }

    /** Loads the feed [link] names (publicOnly) and finds the item. */
    private suspend fun read(link: PageLink, boost: BoostNote): State {
        loader.load(link.feedUrl, publicOnly = true)
        val feed = loader.feed(link.feedUrl) ?: return State.NotFound
        if (!boost.isShow(feed)) return State.NotFound
        return episode(boost, feed, link.feedUrl)?.let { State.Found(it) } ?: State.NotFound
    }

    /** Whether Play may ask Podcast Index: the note has a show GUID and the build has a key. */
    private fun canAskIndex(boost: BoostNote) = boost.showGuid != null && PodcastIndexClient.isConfigured

    /** A show already loaded (subscribed, opened, boosted by follows) whose GUID can be trusted. */
    private fun held(boost: BoostNote): PodcastEpisodeRef? {
        if (boost.showGuid == null) return null
        for ((url, feed) in loader.guidLookupFeeds()) {
            if (!boost.isShow(feed)) continue
            episode(boost, feed, url)?.let { return it }
        }
        return null
    }

    private fun episode(boost: BoostNote, feed: PodcastFeed, feedUrl: String): PodcastEpisodeRef? {
        if (feed.isBlocked) return null
        val item = boost.item(feed.playableEpisodes) ?: return null
        return PodcastEpisodeRef.of(item, feed, feedUrl)
    }

    /** The feed Podcast Index files under the note's show GUID, and its artwork. Only on tap. */
    private suspend fun indexLink(boost: BoostNote): PageLink? {
        val guid = boost.showGuid ?: return null
        if (!PodcastIndexClient.isConfigured) return null
        val show = PodcastIndexClient.show(guid) ?: return null
        return PageLink(show.feedUrl, show.artworkUrl)
    }

    /** The feed a web page names and its og:image, read the way a link preview reads a page: HTML only, the head part. */
    private suspend fun pageLink(page: String): PageLink? = withContext(Dispatchers.IO) {
        if (BoostNote.httpsUrl(page) == null) return@withContext null
        try {
            val request = Request.Builder().url(page)
                .header("User-Agent", "NostrVault/1.0")
                .header("Accept", "text/html")
                .build()
            BoostHttp.client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) return@withContext null
                if (response.header("Content-Type")?.lowercase()?.contains("text/html") != true) return@withContext null
                val body = response.body ?: return@withContext null
                val data = BoostHttp.readPrefix(body.byteStream(), BoostPageFeedLink.MAX_PAGE_BYTES)
                val html = String(data, Charsets.UTF_8)
                val base = response.request.url.toString()
                val feed = BoostPageFeedLink.feedUrl(html, base) ?: return@withContext null
                PageLink(feed, BoostPageFeedLink.imageUrl(html, base))
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }
}
