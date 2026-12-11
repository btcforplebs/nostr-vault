package com.nostrvault.service.relayloading

import android.util.Log
import com.nostrvault.data.model.FeedMode
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.FeedService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Following through the engine (lane D-L). The engine's feed sync already
 * pulls the follows' notes from their own relays (NIP-65 outbox, coverage 2,
 * cap 20) into the Vault's /feed, so the app no longer dials those relays
 * itself: its Following sockets are the Vault routes and your own relays, and
 * "more" is asked of the engine:
 *
 *  - on open and refresh, the newest page ([refreshFollowingFromEngine]); what
 *    it stores reaches the screen through the live /feed REQ;
 *  - while the feed's sockets are open, the newest page again every
 *    [ENGINE_FOLLOWING_REFRESH_MS] ([keepFollowingFresh]): the engine's own
 *    feed sync runs hourly at most, and a follow who posts only to their own
 *    relays has no live REQ from the app any more (Tron, #3521 #4);
 *  - on scroll, the page older than the bottom ([loadOlderFollowingFromEngine]),
 *    before the app pages the Vault and its own relays for the same window.
 *
 * When the engine isn't running (import, a stop, tests) Following falls back
 * to the app's own outbox plan, as before.
 */
private const val TAG = "EngineFollowing"

/** How long a scroll waits for the engine's older page before reading the Vault anyway. */
internal const val ENGINE_OLDER_WAIT_MS = 8_000L

/**
 * Whether the engine fetches this feed's follows from their own relays. Only
 * for the owner: the engine's follow set (and its feed sync) is the owner's,
 * so a second account keeps the app's own outbox plan.
 */
internal fun FeedService.engineOwnsFollowing(): Boolean =
    _feedMode.value == FeedMode.FOLLOWING && engineRunning() &&
        configStore.config.value.localRelayURL("feed") != null &&
        nostrService.activeHexPubkey.isNotEmpty() &&
        nostrService.activeHexPubkey.equals(nostrService.ownerHexPubkey, ignoreCase = true)

/** How often an open Following asks the engine for the newest page. */
internal const val ENGINE_FOLLOWING_REFRESH_MS = 120_000L

@Volatile private var freshLoop: Job? = null

/**
 * Asks the engine for the newest page every [ENGINE_FOLLOWING_REFRESH_MS]
 * while the engine owns Following and the feed's sockets are open (they
 * close after the pause grace in the background). Restarted on each subscribe.
 */
internal fun FeedService.keepFollowingFresh() {
    freshLoop?.cancel()
    if (!engineOwnsFollowing()) return
    freshLoop = scope.launch {
        while (isActive) {
            delay(ENGINE_FOLLOWING_REFRESH_MS)
            if (!engineOwnsFollowing() || feedClients.isEmpty()) break
            refreshFollowingFromEngine()
        }
    }
}

/** One newest-page ask at a time: open, refresh and resume often come together. */
private val refreshing = AtomicBoolean(false)

internal fun engineRunning(): Boolean =
    EngineLoads.available && RelayForegroundService.launchedInputs != null

/** Asks the engine for the follows' newest notes; they land in /feed and on screen. */
internal fun FeedService.refreshFollowingFromEngine() {
    if (!engineOwnsFollowing() || _followedPubkeys.value.isEmpty()) return
    if (!refreshing.compareAndSet(false, true)) return
    scope.launch(Dispatchers.IO) {
        val started = System.currentTimeMillis()
        val res = try {
            EngineLoads.loadOlder("following", System.currentTimeMillis() / 1000)
        } finally {
            refreshing.set(false)
        } ?: return@launch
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
