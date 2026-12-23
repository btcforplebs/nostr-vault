package com.nostrvault.data.podcast

import com.nostrvault.BuildConfig
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Request
import java.util.concurrent.ConcurrentHashMap

/**
 * Finds a show's feed by its `podcast:guid` in Podcast Index, for a boost
 * note whose page names no feed (Boost Me Bitch, Fountain). Needs
 * `PODCAST_INDEX_KEY` / `PODCAST_INDEX_SECRET` in the gitignored
 * local.properties; without them [isConfigured] is false and nothing is asked.
 * The feed it names is still read under the boost-note rules ([BoostNoteResolver]).
 *
 * Answers are kept in memory for the session: a show, or a real reply that
 * names none. A network error or a non-2xx status is not kept, so the next tap
 * asks again (Tron, #3974). Apple twin: PodcastIndexClient.swift.
 */
object PodcastIndexClient {
    /** A `byguid` reply is about 2 KB. */
    private const val MAX_REPLY_BYTES = 256 * 1024

    val credentials: PodcastIndexApi.Credentials? by lazy {
        PodcastIndexApi.Credentials.of(BuildConfig.PODCAST_INDEX_KEY, BuildConfig.PODCAST_INDEX_SECRET)
    }

    val isConfigured: Boolean get() = credentials != null

    private sealed class Outcome {
        data class Answered(val show: PodcastIndexApi.Show?) : Outcome()
        data object Failed : Outcome()
    }

    /** Held answers by lowercase GUID; a null value is a real "no such show". */
    private val answers = ConcurrentHashMap<String, Answer>()
    private data class Answer(val show: PodcastIndexApi.Show?)
    private val inFlight = ConcurrentHashMap<String, CompletableDeferred<Outcome>>()

    /** The show filed under [guid], or null (no key, no match, any error). */
    suspend fun show(guid: String): PodcastIndexApi.Show? {
        val key = guid.lowercase()
        answers[key]?.let { return it.show }
        val mine = CompletableDeferred<Outcome>()
        val outcome = inFlight.putIfAbsent(key, mine)?.await() ?: try {
            fetch(guid).also { mine.complete(it) }
        } finally {
            if (!mine.isCompleted) mine.complete(Outcome.Failed)
            inFlight.remove(key)
        }
        if (outcome !is Outcome.Answered) return null
        answers[key] = Answer(outcome.show)
        return outcome.show
    }

    /** Whether a real reply about [guid] is held (show or none). */
    fun answered(guid: String): Boolean = answers.containsKey(guid.lowercase())

    private suspend fun fetch(guid: String): Outcome = withContext(Dispatchers.IO) {
        val c = credentials ?: return@withContext Outcome.Answered(null)
        val url = PodcastIndexApi.byGuidUrl(guid) ?: return@withContext Outcome.Answered(null)
        val builder = Request.Builder().url(url)
        val headers = PodcastIndexApi.headers(c, System.currentTimeMillis() / 1000, "NostrVault/${BuildConfig.VERSION_NAME}")
        for ((name, value) in headers) builder.header(name, value)
        try {
            BoostHttp.client.newCall(builder.build()).execute().use { response ->
                if (!response.isSuccessful) return@withContext Outcome.Failed
                val bytes = BoostHttp.readCapped(response.body?.byteStream() ?: return@withContext Outcome.Failed, MAX_REPLY_BYTES)
                    ?: return@withContext Outcome.Failed
                Outcome.Answered(PodcastIndexApi.show(String(bytes, Charsets.UTF_8), guid))
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            Outcome.Failed
        }
    }
}
