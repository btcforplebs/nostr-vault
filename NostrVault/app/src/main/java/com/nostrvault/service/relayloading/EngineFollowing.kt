package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.data.model.FeedMode
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.FeedService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Following through the engine (lane D-L). The engine's feed sync already
 * pulls the follows' notes from their own relays (NIP-65 outbox, coverage 2,
 * cap 20) into the Vault's /feed, so the app no longer dials those relays
 * itself: its Following sockets are the Vault routes and your own relays, and
 * "more" is asked of the engine:
 *
 *  - on open and refresh, the newest page ([refreshFollowingFromEngine]); what
 *    it stores reaches the screen through the live /feed REQ;
 *  - on scroll, the page older than the bottom ([loadOlderFollowingFromEngine]),
 *    before the app pages the Vault and its own relays for the same window.
 *
 * When the engine isn't running (import, a stop, tests) Following falls back
 * to the app's own outbox plan, as before.
 */
private const val TAG = "EngineFollowing"

/** How long a scroll waits for the engine's older page before reading the Vault anyway. */
internal const val ENGINE_OLDER_WAIT_MS = 8_000L

/** Whether the engine fetches this feed's follows from their own relays. */
internal fun FeedService.engineOwnsFollowing(): Boolean =
    _feedMode.value == FeedMode.FOLLOWING && engineRunning() &&
        configStore.config.value.localRelayURL("feed") != null

internal fun engineRunning(): Boolean =
    EngineLoads.available && RelayForegroundService.launchedInputs != null

/** Asks the engine for the follows' newest notes; they land in /feed and on screen. */
internal fun FeedService.refreshFollowingFromEngine() {
    if (!engineOwnsFollowing() || _followedPubkeys.value.isEmpty()) return
    scope.launch(Dispatchers.IO) {
        val started = System.currentTimeMillis()
        val res = EngineLoads.loadOlder("following", System.currentTimeMillis() / 1000) ?: return@launch
        Log.i(TAG, "Following newest page: stored=${res.stored} relays=${res.relays} unreached=${res.unreached.size} in ${System.currentTimeMillis() - started} ms")
    }
}

/**
 * The engine's page older than [bottomSec], waited for up to
 * [ENGINE_OLDER_WAIT_MS], so the Vault read that follows finds it in /feed.
 * Returns at once when the engine doesn't own this feed.
 */
internal suspend fun FeedService.loadOlderFollowingFromEngine(bottomSec: Long) {
    if (!engineOwnsFollowing()) return
    val started = System.currentTimeMillis()
    val res = withTimeoutOrNull(ENGINE_OLDER_WAIT_MS) { EngineLoads.loadOlder("following", bottomSec) }
    Log.i(TAG, "Following older page from $bottomSec: stored=${res?.stored} done=${res?.done} relays=${res?.relays} in ${System.currentTimeMillis() - started} ms")
}
