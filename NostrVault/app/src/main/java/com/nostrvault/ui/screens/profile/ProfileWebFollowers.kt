package com.nostrvault.ui.screens.profile

import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FollowerSnapshot
import com.nostrvault.data.model.TrustLinks
import com.nostrvault.data.model.VaultContentFilter
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.FeedService
import com.nostrvault.service.NostrService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Where a profile's Followers number comes from, counted only inside your
 * web (Logen 2026-11-27: "followers counted only inside your web, on other
 * people's profiles too"). Relay COUNTs and Vertex count everyone, so they
 * only fill the label's "· M total" (Logen 2026-12-01, after binsky saw 494
 * on NV vs ~1,500 on Yakihonne).
 */
internal class ProfileWebFollowers(
    private val feedService: FeedService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
) {
    /**
     * Your own: the relay's ledger (spam and blocked left out) judged by the
     * rule the Vault's Followers tab uses, so the header matches its
     * default web-only list. Null when the ledger can't be read.
     */
    suspend fun own(pk: String): Own? = withContext(Dispatchers.IO) {
        val ledger = runCatching { FollowerSnapshot.parse(HavenBridge.getFollowers(pk)) }.getOrNull()
            ?: return@withContext null
        val judged = feedService.followersJudged(ledger.without(feedService.blockedHexForActiveAccount()), pk).current
        Own(inWeb = judged.count { !it.outside }, all = judged.size)
    }

    /** Your own ledger: followers in your web, and all of them (spam and blocked left out). */
    data class Own(val inWeb: Int, val all: Int)

    /**
     * Everyone who follows [pk], for the "· M total" half of the label:
     * Vertex's count when it answers (Settings > Privacy, off by default),
     * else the largest NIP-45 COUNT a relay gives. [onTotal] gets each
     * better number; nothing when no source answers, so M stays hidden.
     */
    suspend fun totals(pk: String, onTotal: (Int) -> Unit) = coroutineScope {
        launch { nostrService.fetchVertexFollowerCount(pk)?.let { onTotal(it) } }
        // primal answers COUNT; damus is out (bans this house, Logen 11-29).
        val relays = (COUNT_RELAYS + configStore.config.value.readRelays.take(3))
            .distinctBy { it.trim().trimEnd('/').lowercase() }
        val filter = mapOf("kinds" to listOf(3), "#p" to listOf(pk))
        for (url in relays) launch { nostrService.countEvents(url, filter)?.let { onTotal(it) } }
    }

    /** Your follows who follow [pk], from the relay's links file; empty when it has no entry. */
    suspend fun linked(pk: String): List<String> = withContext(Dispatchers.IO) {
        val dir = configStore.config.value.relayDataDir ?: return@withContext emptyList()
        val text = runCatching { File(dir, TrustLinks.FILE_NAME).readText() }.getOrNull() ?: return@withContext emptyList()
        TrustLinks.bridges(text, pk, nostrService.activeHexPubkey, feedService.followedPubkeys.value.toSet()).orEmpty()
    }

    /** Someone else's: [linked] plus [sampled] followers, those outside [trusted] (your web) left out. */
    fun others(linked: Collection<String>, sampled: Collection<String>, trusted: Set<String>): Int? {
        val me = nostrService.activeHexPubkey
        val whitelist = configStore.config.value.whitelistedNpubs?.mapNotNull { nostrService.npubToHex(it) }?.toSet().orEmpty()
        return ProfileWebRules.followersInWeb(linked, sampled, { VaultContentFilter.isOutside(it, me, whitelist, trusted) }, trusted.isNotEmpty())
    }

    companion object {
        private val COUNT_RELAYS = listOf("wss://relay.primal.net")
    }
}

/**
 * The profile header's Followers label: "N in your web · M total". [inWeb]
 * is null until known; [partial] adds "+" to N while more followers may be
 * in your web than were seen; [total] is null when no source knows it.
 */
internal data class FollowerLabel(val inWeb: Int? = null, val partial: Boolean = false, val total: Int? = null) {
    companion object {
        const val WHY = "Only people in your web of trust are counted, so bots and spam are left out."

        /**
         * [exact]: [inWeb] came from your own follower ledger. Otherwise N is
         * a lower bound unless every follower was [seen] (seen >= total).
         * M never reads below what was seen or counted in your web.
         */
        fun of(inWeb: Int?, exact: Boolean, seen: Int, total: Int?): FollowerLabel {
            val m = total?.let { maxOf(it, seen, inWeb ?: 0) }
            val partial = inWeb != null && inWeb > 0 && !exact && (m == null || seen < m)
            return FollowerLabel(inWeb, partial, m)
        }
    }
}
