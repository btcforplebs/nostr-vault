package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.service.NostrService
import com.nostrvault.service.profileRelayUrls
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A profile's notes through the engine (lane D-L). The engine asks the
 * person's write relays from the directory (fallback relays only when they
 * have no list and you opted in), one cursor per relay, and stores a follow's
 * notes in /feed, where the profile's open /feed REQ shows them; a stranger's
 * come back in the answer. It says where each relay is, so the page holds back
 * what could have a gap above it (ProfilePager). The stream keeps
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

/**
 * Whose turn it is in the engine's one scroll per person. It goes on from its
 * own cursors and starts over only for a newer `until` than the scroll began
 * with, so the same profile open twice shares one: the page you go back to
 * would skip what the other loaded. Twin of iOS `ProfileEngineTurns`.
 */
internal object EngineProfileTurns {
    private const val KEPT = 64
    private class Turn(val asker: Any, val top: Long)
    private val last = object : LinkedHashMap<String, Turn>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<String, Turn>) = size > KEPT
    }

    /** The `until` to ask with: [top], this page's own scroll, or a new one from now when it has none or another page has asked since. */
    @Synchronized
    fun until(pubkey: String, asker: Any, top: Long?, now: Long): Long {
        val turn = last[pubkey]
        if (top != null && turn?.asker === asker && turn.top == top) return top
        val fresh = maxOf(now, (turn?.top ?: 0) + 1)
        last[pubkey] = Turn(asker, fresh)
        return fresh
    }
}
