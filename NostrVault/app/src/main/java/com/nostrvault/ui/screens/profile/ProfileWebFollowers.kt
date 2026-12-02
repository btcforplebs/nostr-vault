package com.nostrvault.ui.screens.profile

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FollowerSnapshot
import com.nostrvault.data.model.VertexReputation
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Where a profile's Following and Followers numbers come from (Logen
 * 2026-12-02: "Just use Vertex for following numbers"): Vertex when Settings
 * > Privacy has it on and it answers, else relay counts (see [FollowCounts]).
 */
internal class ProfileWebFollowers(
    private val feedService: FeedService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) {
    /**
     * How many followers your own relay's ledger holds, spam and blocked left
     * out. Null when the ledger can't be read.
     */
    suspend fun own(pk: String): Int? = withContext(Dispatchers.IO) {
        val ledger = runCatching { FollowerSnapshot.parse(HavenBridge.getFollowers(pk)) }.getOrNull()
            ?: return@withContext null
        ledger.without(feedService.blockedHexForActiveAccount()).current.size
    }

    /**
     * [onVertex] gets Vertex's answer when it gives one (off by default);
     * [onCount] gets each NIP-45 COUNT a relay gives, the stand-in when
     * Vertex is off or silent.
     */
    suspend fun sources(pk: String, onVertex: (VertexReputation.Reply.Followers) -> Unit, onCount: (Int) -> Unit) = coroutineScope {
        launch { nostrService.fetchVertexReputation(pk)?.let(onVertex) }
        // primal answers COUNT; damus is out (bans this house, Logen 11-29).
        val relays = (COUNT_RELAYS + configStore.config.value.readRelays.take(3))
            .distinctBy { it.trim().trimEnd('/').lowercase() }
        val filter = mapOf("kinds" to listOf(3), "#p" to listOf(pk))
        for (url in relays) launch { nostrService.countEvents(url, filter)?.let(onCount) }
    }

    companion object {
        private val COUNT_RELAYS = listOf("wss://relay.primal.net")
    }
}

/**
 * The profile header's two numbers, `123 Following` and `1.3k Followers`, and
 * the same two on the list's tabs. Same rules on Apple and web (Tory, Tom
 * 2026-12-02). Null reads "—".
 */
data class FollowCounts(val following: Int? = null, val followers: Int? = null, val followersPlus: Boolean = false) {
    companion object {
        /**
         * Following: Vertex's `follows`, else the contact list's length.
         * Followers: Vertex's count, else the largest relay COUNT or list
         * seen ([counted]) with "+", since relays never hold everyone.
         */
        fun of(vertex: VertexReputation.Reply.Followers?, contacts: Int?, counted: Int?): FollowCounts {
            val fallback = counted?.takeIf { it > 0 }
            return FollowCounts(
                following = vertex?.follows ?: contacts,
                followers = vertex?.count ?: fallback,
                followersPlus = vertex == null && fallback != null,
            )
        }
    }
}
