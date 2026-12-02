package com.nostrvault.ui.screens.profile

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FollowerSnapshot
import com.nostrvault.data.model.TrustLinks
import com.nostrvault.data.model.VaultContentFilter
import com.nostrvault.data.model.VertexReputation
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Where a profile's Following and follower numbers come from (Logen
 * 2026-12-02, 8bc5402e: one follower number). Settings > Appearance >
 * Follower Counts from Vertex off: the followers inside your web of trust.
 * On: Vertex's counts, relay counts until it answers (see [FollowCounts]).
 */
internal class ProfileWebFollowers(
    private val feedService: FeedService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) {
    /**
     * Your own relay's ledger, spam and blocked left out: how many followers
     * it holds, and how many of them are in your web (the Vault Followers
     * tab's rule). Null when the ledger can't be read.
     */
    suspend fun own(pk: String): Own? = withContext(Dispatchers.IO) {
        val ledger = runCatching { FollowerSnapshot.parse(HavenBridge.getFollowers(pk)) }.getOrNull()
            ?: return@withContext null
        val judged = feedService.followersJudged(ledger.without(feedService.blockedHexForActiveAccount()), pk).current
        Own(all = judged.size, inWeb = judged.count { !it.outside })
    }

    data class Own(val all: Int, val inWeb: Int)

    /** Your follows who follow [pk], from the relay's links file; empty when it has no entry. */
    suspend fun linked(pk: String): List<String> = withContext(Dispatchers.IO) {
        val dir = configStore.config.value.relayDataDir ?: return@withContext emptyList()
        val text = runCatching { File(dir, TrustLinks.FILE_NAME).readText() }.getOrNull() ?: return@withContext emptyList()
        TrustLinks.bridges(text, pk, nostrService.activeHexPubkey, feedService.followedPubkeys.value.toSet()).orEmpty()
    }

    /**
     * Someone else's followers in your web: [linked] plus [sampled], those
     * outside [trusted] left out. Null while your web hasn't loaded.
     */
    fun inWeb(linked: Collection<String>, sampled: Collection<String>, trusted: Set<String>): Int? {
        if (trusted.isEmpty()) return null
        val me = nostrService.activeHexPubkey
        val whitelist = configStore.config.value.whitelistedNpubs?.mapNotNull { nostrService.npubToHex(it) }?.toSet().orEmpty()
        return (linked.asSequence() + sampled.asSequence()).distinct().count { !VaultContentFilter.isOutside(it, me, whitelist, trusted) }
    }

    /** Settings > Appearance > Follower Counts from Vertex. */
    val vertexOn: Boolean get() = configStore.config.value.vertexLookups

    /**
     * With Vertex on only (the in-web count needs neither): [onVertex] gets
     * Vertex's answer; [onCount] gets each NIP-45 COUNT a relay gives, the
     * stand-in until Vertex answers.
     */
    suspend fun sources(pk: String, onVertex: (VertexReputation.Reply.Followers) -> Unit, onCount: (Int) -> Unit) = coroutineScope {
        if (!vertexOn) return@coroutineScope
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
 * The profile header's two numbers and the same two on the list's tabs:
 * `123 Following` and one follower number (Logen 2026-12-02, 8bc5402e).
 * [network] false: `494 in web of trust`; true: `1.5k in network`. Null
 * reads "—"; [followersPlus] adds "+" to a number that may be low.
 */
data class FollowCounts(
    val following: Int? = null,
    val followers: Int? = null,
    val followersPlus: Boolean = false,
    val network: Boolean = false,
) {
    companion object {
        /**
         * Vertex off ([vertexOn] false): followers in your web, [inWeb], with
         * "+" unless it came from your own ledger ([exact]), since relays
         * show only some of someone's followers. Following: their contact list.
         *
         * Vertex on: Vertex's count and `follows`; until it answers, the
         * largest relay COUNT or list seen ([counted]) with "+".
         */
        fun of(
            vertexOn: Boolean,
            vertex: VertexReputation.Reply.Followers?,
            contacts: Int?,
            counted: Int?,
            inWeb: Int?,
            exact: Boolean,
        ): FollowCounts {
            if (!vertexOn) return FollowCounts(contacts, inWeb, inWeb != null && inWeb > 0 && !exact, network = false)
            val fallback = counted?.takeIf { it > 0 }
            return FollowCounts(
                following = vertex?.follows ?: contacts,
                followers = vertex?.count ?: fallback,
                followersPlus = vertex == null && fallback != null,
                network = true,
            )
        }
    }
}
