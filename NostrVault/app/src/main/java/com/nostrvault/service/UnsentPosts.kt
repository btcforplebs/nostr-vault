package com.nostrvault.service

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * Which posts the relay stopped sending. It keeps a post no relay took in `blast_queue.json`, tries again for 7 days,
 * then drops it (haven-go blast_pending.go) and tells nobody. The app sees only that file, so a post counts as given
 * up when the file proves it: still listed past its 7 days (the relay drops it before trying again), or gone with no
 * try due before then. A post that is gone after a last try may have been sent, so nothing is said. Pure for the tests.
 */
internal object UnsentPosts {
    const val FILE = "blast_queue.json"
    const val KEPT_SECONDS = 7 * 24 * 3600L

    @Serializable
    data class Waiting(
        val event: JsonObject,
        @SerialName("queued_at") val queuedAt: Long,
        @SerialName("next_at") val nextAt: Long = 0,
    ) {
        val id: String get() = text("id")
        val author: String get() = text("pubkey")
        val kind: Int get() = text("kind").toIntOrNull() ?: -1
        val endsAt: Long get() = queuedAt + KEPT_SECONDS
        private fun text(name: String) = (event[name] as? JsonPrimitive)?.contentOrNull.orEmpty()

        /** What tells the person which post it is: its title, else its first words, else what it was. */
        val label: String
            get() {
                val title = (event["tags"] as? JsonArray).orEmpty().filterIsInstance<JsonArray>()
                    .firstOrNull { (it.getOrNull(0) as? JsonPrimitive)?.contentOrNull == "title" }
                    ?.let { (it.getOrNull(1) as? JsonPrimitive)?.contentOrNull }
                val words = title?.takeIf { it.isNotBlank() } ?: text("content")
                val line = words.trim().replace(Regex("\\s+"), " ")
                return when {
                    line.isEmpty() -> "a post with no text"
                    line.length <= LABEL_MAX -> "“$line”"
                    else -> "“${line.take(LABEL_MAX).trimEnd()}…”"
                }
            }
    }

    /** What a person writes and calls a post. Lists, reactions, reposts and deletes also wait in the file. */
    private val POST_KINDS = setOf(1, 20, 21, 22, 1068, 1111, 9802, 30023, 30402, 34235, 34236)
    private const val LABEL_MAX = 60
    private const val NAMED_MAX = 3
    private val json = Json { ignoreUnknownKeys = true }

    /** Null when the file can't be read just now. */
    fun parse(text: String): List<Waiting>? = runCatching { json.decodeFromString<List<Waiting>?>(text).orEmpty() }.getOrNull()

    /** The posts given up between the last look ([before]) and this one ([now], at [nowSeconds]). */
    fun givenUp(before: Collection<Waiting>, now: Collection<Waiting>, nowSeconds: Long): List<Waiting> {
        val listed = now.map { it.id }.toSet()
        val gone = before.filter { it.id !in listed && it.nextAt >= it.endsAt }
        return (now + gone).filter { it.kind in POST_KINDS && it.endsAt < nowSeconds }.distinctBy { it.id }
    }

    /** Until the next look. Often near a post's end, to read the time of its last try; seldom otherwise. */
    fun nextLookMs(waiting: Collection<Waiting>, nowSeconds: Long): Long {
        val left = (waiting.filter { it.endsAt >= nowSeconds }.minOfOrNull { it.endsAt } ?: return HOUR_MS) - nowSeconds
        // One second past the end the relay has not looked yet, most of the time.
        return if (left < LAST_TRIES_SECONDS) minOf(TEN_MINUTES_MS, (left + 1) * 1000) else HOUR_MS
    }

    fun message(posts: List<Waiting>): String {
        val names = posts.take(NAMED_MAX).joinToString(", ") { it.label }
        val more = if (posts.size > NAMED_MAX) " and ${posts.size - NAMED_MAX} more" else ""
        return if (posts.size == 1) "A post didn't go out in 7 days, so your Vault stopped trying: $names. It's still saved in your Vault."
        else "${posts.size} posts didn't go out in 7 days, so your Vault stopped trying: $names$more. They're still saved in your Vault."
    }

    private const val HOUR_MS = 3_600_000L
    private const val TEN_MINUTES_MS = 600_000L
    /** The relay's longest wait between tries is 6 h. */
    private const val LAST_TRIES_SECONDS = 7 * 3600L
}
