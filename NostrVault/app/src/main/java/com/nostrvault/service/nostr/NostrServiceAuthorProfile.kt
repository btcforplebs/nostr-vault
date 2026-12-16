package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import java.util.concurrent.ConcurrentHashMap

/**
 * Someone else's newest profile, read where they write it. A person with few
 * relays may put a lud16 change only on their own write relays (kind 10002),
 * so the indexes and our relays keep serving the old one and a zap goes to the
 * old address (Logen go 7be696c3, 2026-12-16). Apple twin: none yet.
 */

/** When each pubkey's kind 0 was last asked of its own relays (ms), so reopening a profile doesn't ask again at once. */
private val authorRefreshAt = ConcurrentHashMap<String, Long>()

/** How long an opened profile's own-relay check counts as fresh. A zap always asks. */
internal const val AUTHOR_REFRESH_TTL_MS = 5 * 60_000L

/**
 * [pubkey]'s newest kind 10002 as (read, write) relays, asked fresh of the
 * indexes, the profile relays and a few of ours; null when none answered.
 * Also caches it for [NostrService.relayLists] / [NostrService.outboxRelays].
 */
suspend fun NostrService.lookupAuthorRelayList(pubkey: String, timeoutMs: Long = 4_000): Pair<List<String>, List<String>>? {
    if (pubkey.isEmpty()) return null
    val ask = ProfileIndexers.lookupRelays(
        outboxRelays.value[pubkey].orEmpty() + PROFILE_RELAYS + configStore.config.value.readRelays.take(3))
    val event = lookupNewestReplaceable(10002, pubkey, ask, timeoutMs).event ?: return null
    parseRelayListEvent(event.pubkey, event.tags, event.createdAt)
    return profileRepository.parseRelayListTags(event.tags)
}

/**
 * Asks [pubkey]'s own write relays, the profile indexers and our relays for
 * their newest kind 0, and shows it when newer than the one held. Without
 * [force], at most once per [AUTHOR_REFRESH_TTL_MS] per person. Returns the
 * profile held after.
 */
suspend fun NostrService.refreshAuthorProfile(pubkey: String, force: Boolean = false, timeoutMs: Long = 6_000): FeedProfile? {
    if (pubkey.isEmpty()) return null
    val now = System.currentTimeMillis()
    if (!force) {
        val last = authorRefreshAt[pubkey]
        if (last != null && now - last < AUTHOR_REFRESH_TTL_MS) return profiles.value[pubkey]
    }
    authorRefreshAt[pubkey] = now
    if (authorRefreshAt.size > 2_000) authorRefreshAt.entries.removeAll { now - it.value >= AUTHOR_REFRESH_TTL_MS }
    val write = outboxRelays.value[pubkey] ?: lookupAuthorRelayList(pubkey, timeoutMs / 2)?.second.orEmpty()
    val relays = ProfileIndexers.authorLookupRelays(write, configStore.config.value.readRelays)
    return refreshNewestProfile(pubkey, relays, timeoutMs)
}
