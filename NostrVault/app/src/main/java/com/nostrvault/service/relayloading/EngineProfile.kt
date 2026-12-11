package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.service.NostrService
import com.nostrvault.service.profileRelayUrls
import com.nostrvault.ui.screens.profile.ProfileFirstLoad
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A profile's notes through the engine (lane D-L). The engine asks the
 * person's write relays from the directory (fallback relays only when they
 * have no list and you opted in), one cursor per relay, and stores the notes
 * in /feed, where the profile's open /feed REQ shows them. The stream keeps
 * its usual relays for their profile, contacts, tagged and live notes; no
 * 6 s wait for a relay list.
 */
private const val TAG = "EngineProfile"

/** How long an older profile page waits for the engine before the Vault is read anyway. */
internal const val ENGINE_PROFILE_WAIT_MS = 8_000L

/**
 * The relays a profile stream opens when the engine pages the notes: the
 * usual profile set (local, 3 read relays, up to 3 of their write relays,
 * capped at 6), which also brings their kind 0, contacts and live notes, plus
 * /feed, where the engine's pages land. Nothing it doesn't already dial.
 */
internal fun NostrService.engineProfileRelayUrls(pubkey: String): List<String> =
    (profileRelayUrls(pubkey) + listOfNotNull(configStore.config.value.localRelayURL("feed"))).distinct()

/**
 * The engine's page of [pubkey]'s notes older than [untilSec], waited for up
 * to [waitMs]. Null when the engine couldn't answer or ran out of time.
 */
internal suspend fun loadProfileFromEngine(pubkey: String, untilSec: Long, waitMs: Long = ENGINE_PROFILE_WAIT_MS): LoadResult? {
    val started = System.currentTimeMillis()
    val res = withTimeoutOrNull(waitMs) { EngineLoads.loadProfile(pubkey, untilSec) }
    Log.i(TAG, "profile ${pubkey.take(8)} until $untilSec: stored=${res?.stored} done=${res?.done} relays=${res?.relays} in ${System.currentTimeMillis() - started} ms")
    return res
}

/** How long what the engine stored takes to reach an open /feed REQ. */
internal const val ENGINE_STORE_SETTLE_MS = 300L

/**
 * A profile's first page from the engine: it stores their notes in /feed,
 * which the open [stream] shows as they land; [done] once it answered (the
 * load is over). Someone with no relay list gets the fallback relays, as
 * before. An engine that can't answer hands over to [fallback]. Nothing
 * happens once the screen has moved on ([current] false).
 */
internal fun firstProfilePageFromEngine(
    scope: CoroutineScope,
    pubkey: String,
    stream: NostrService.ProfileStream,
    current: () -> Boolean,
    fallback: () -> Unit,
    done: () -> Unit,
) {
    scope.launch {
        val res = loadProfileFromEngine(pubkey, System.currentTimeMillis() / 1000, ProfileFirstLoad.EOSE_WAIT_MS)
        if (!current()) return@launch
        if (res == null) { fallback(); return@launch }
        if (pubkey in res.unreached) stream.addRelays(ProfileFirstLoad.FALLBACK_RELAYS)
        delay(ENGINE_STORE_SETTLE_MS)
        if (current()) done()
    }
}
