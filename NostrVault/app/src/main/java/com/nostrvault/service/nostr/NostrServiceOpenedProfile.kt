package com.nostrvault.service

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.remote.LookupSocketPool
import com.nostrvault.service.NostrService.Companion.PROFILE_RELAYS
import com.nostrvault.service.NostrService.Companion.PROFILE_TTL_MS
import com.nostrvault.service.NostrService.Companion.TEMP_CLIENT_DISCONNECT_MS
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.util.UUID

/**
 * The profile someone just opened: its kind 0 is asked of the profile
 * relays now. Through [NostrService.fetchMissingProfiles] it waited for the
 * metadata pool's 2 s batch, so a person whose kind 0 isn't on your read
 * relays showed a blank header for 2.4-2.9 s (NV_PROFILE_LOAD_ANDROID
 * 2026-12-07, fix 3). The profile stream already asks your read relays and
 * their outbox; this adds the indexes beside it, on the pooled lookup sockets.
 */
fun NostrService.fetchOpenedProfile(pubkey: String) {
    // Their own write relays too, even with a fresh copy held: a person with
    // few relays may have changed it only there (Logen go 7be696c3).
    scope.launch(Dispatchers.IO) { runCatching { refreshAuthorProfile(pubkey) } }
    if (!openedProfileNeedsFetch(_profiles.value[pubkey], System.currentTimeMillis())) return
    val subId = "opened-${UUID.randomUUID().toString().take(8)}"
    val filter = buildFilterJson(buildMap<String, Any> {
        put("kinds", listOf(0))
        put("authors", listOf(pubkey))
        put("limit", 1)
    })
    for (relayUrl in openedProfileRelays()) {
        if (!isValidRelayUrl(relayUrl)) continue
        scope.launch(Dispatchers.IO) {
            lookupPool.query(relayUrl, subId, listOf(filter), TEMP_CLIENT_DISCONNECT_MS) { msg ->
                launch(Dispatchers.Default) { processRelayMessage(msg, relayUrl) }
            }
        }
    }
}

/** The kind-0 indexes, primus first, then the profile indexers a save goes to, once each. */
internal fun openedProfileRelays(): List<String> =
    (PROFILE_RELAYS + ProfileIndexers.RELAYS).distinctBy { LookupSocketPool.relayKey(it) }

/** No cached kind 0, or one past [PROFILE_TTL_MS]. A legacy entry with no stamp counts as fresh. */
internal fun openedProfileNeedsFetch(cached: FeedProfile?, now: Long): Boolean {
    if (cached == null) return true
    val fetchedAt = cached.fetchedAt ?: return false
    return now - fetchedAt >= PROFILE_TTL_MS
}
