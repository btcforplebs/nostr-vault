package com.nostrvault.data.model

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/**
 * Vertex's Verify Reputation service (vertexlab.io), the follower count
 * npub.world shows. The app sends a signed kind 5312 request naming the
 * profile; Vertex answers with a kind 6312 whose first entry is that profile,
 * or a kind 7000 error (e.g. a key with no credits). Mirrors iOS
 * VertexReputation.
 * https://vertexlab.io/docs/endpoints/verify-reputation/
 */
object VertexReputation {
    const val RELAY_URL = "wss://relay.vertexlab.io"
    /** The key Vertex signs its answers with. Anything else tagging our request is ignored. */
    const val SERVICE_PUBKEY = "b0565a0d950477811f35ff76e5981ede67a90469a97feec13dc17f36290debfe"

    const val REQUEST_KIND = 5312
    const val RESULT_KIND = 6312
    const val FEEDBACK_KIND = 7000

    /** Most followers Vertex lists after the target (its docs' maximum). */
    const val TOP_LIMIT = 100

    fun requestTags(target: String): List<List<String>> =
        listOf(listOf("param", "target", target), listOf("param", "limit", TOP_LIMIT.toString()))

    sealed interface Reply {
        /**
         * The target's [count] of followers and [follows] (how many it
         * follows, null when absent), and its top followers by rank, at
         * most [TOP_LIMIT].
         */
        data class Followers(val count: Int, val follows: Int? = null, val top: List<String> = emptyList()) : Reply
        /** Vertex refused; use the relay count instead. */
        data class Failed(val message: String) : Reply
    }

    private val json = Json { ignoreUnknownKeys = true }

    /**
     * Reads one event from Vertex's relay. Null means it isn't the answer to
     * [requestId] (wrong author, wrong request, or a non-final status), so
     * keep waiting.
     */
    fun reply(
        kind: Int, pubkey: String, tags: List<List<String>>, content: String,
        requestId: String, target: String,
    ): Reply? {
        if (pubkey != SERVICE_PUBKEY) return null
        if (tags.none { it.size >= 2 && it[0] == "e" && it[1] == requestId }) return null
        return when (kind) {
            RESULT_KIND -> {
                val entries = runCatching { json.parseToJsonElement(content).jsonArray }.getOrNull()
                val first = entries?.firstOrNull() as? JsonObject
                val followers = first?.get("followers")?.jsonPrimitive?.intOrNull
                if (first?.get("pubkey")?.jsonPrimitive?.contentOrNull != target || followers == null || followers < 0) {
                    Reply.Failed("unreadable result")
                } else {
                    val follows = first["follows"]?.jsonPrimitive?.intOrNull?.takeIf { it >= 0 }
                    val top = entries.drop(1).mapNotNull { (it as? JsonObject)?.get("pubkey")?.jsonPrimitive?.contentOrNull }
                        .filter { it.length == 64 && it != target }.distinct().take(TOP_LIMIT)
                    Reply.Followers(followers, follows, top)
                }
            }
            FEEDBACK_KIND -> {
                val status = tags.firstOrNull { it.size >= 2 && it[0] == "status" }
                if (status == null || status[1] != "error") null
                else Reply.Failed(status.getOrNull(2) ?: "error")
            }
            else -> null
        }
    }

    /**
     * Answers kept for a while so reopening a profile doesn't spend another
     * request, and a pause after a refusal so a key without credits doesn't
     * send every profile it opens to Vertex for nothing.
     */
    class Cache {
        private val answers = HashMap<String, Pair<Reply.Followers, Long>>()
        private var refusedAtMs: Long? = null

        @Synchronized
        fun answer(target: String, nowMs: Long): Reply.Followers? {
            val (reply, at) = answers[target] ?: return null
            return reply.takeIf { nowMs - at < ANSWER_LIFETIME_MS }
        }

        fun followers(target: String, nowMs: Long): Int? = answer(target, nowMs)?.count

        @Synchronized
        fun shouldAsk(nowMs: Long): Boolean {
            val refused = refusedAtMs ?: return true
            return nowMs - refused >= REFUSAL_PAUSE_MS
        }

        @Synchronized
        fun record(reply: Reply, target: String, nowMs: Long) {
            when (reply) {
                is Reply.Followers -> {
                    answers[target] = reply to nowMs
                    refusedAtMs = null
                }
                is Reply.Failed -> refusedAtMs = nowMs
            }
        }

        companion object {
            const val ANSWER_LIFETIME_MS = 30 * 60 * 1000L
            const val REFUSAL_PAUSE_MS = 30 * 60 * 1000L
        }
    }
}
