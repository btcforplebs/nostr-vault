package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.NostrService.Companion.TAG
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.ConcurrentLinkedQueue
import kotlin.coroutines.cancellation.CancellationException

/**
 * A profile save that says where it landed: "Saved to N relays, including
 * purplepag.es and Primal" (Logen go 7be696c3, 2026-12-16). A person with
 * few relays could save a lud16 that nobody else ever saw.
 */

/**
 * Sends a kind 0 to the author's relays ([plan]) and the profile [indexers]
 * in one pass, waiting for each relay's OK. [onBroadcastOutcome] is decided by
 * [PublishTargets.Plan.confirmed] alone, as in [sendConfirmed]; [onReach] gets
 * every relay that took it, once all have answered, and only when the author's
 * relays accepted it on that pass. If none did, the usual retries
 * ([broadcastConfirmed]) decide the outcome and nothing is counted.
 */
internal fun NostrService.sendTracked(
    event: NostrEvent,
    plan: PublishTargets.Plan,
    indexers: List<String>,
    onBroadcastOutcome: ((BroadcastTally.Outcome) -> Unit)?,
    onReach: (List<String>) -> Unit,
) {
    val targets = (plan.all + indexers).filter { isValidRelayUrl(it) }
    val confirmed = plan.confirmed.toSet()
    val tally = BroadcastTally(plan.confirmed.size)
    val accepted = ConcurrentLinkedQueue<String>()
    scope.launch {
        coroutineScope {
            for (url in targets) launch(Dispatchers.IO) {
                val (ok, message) = try {
                    publishAwaitingOk(event, url, timeoutMs = 10_000)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    false to "connection failed"
                }
                if (ok || message.lowercase().startsWith("duplicate:")) accepted.add(url) else Log.w(TAG, "Profile to $url not accepted: $message")
                if (url in confirmed && tally.record(url, ok, message) == BroadcastTally.Outcome.ACCEPTED) {
                    onBroadcastOutcome?.let { withContext(Dispatchers.Main) { it(BroadcastTally.Outcome.ACCEPTED) } }
                }
            }
        }
        if (tally.outcome == BroadcastTally.Outcome.ACCEPTED) {
            val took = accepted.toList()
            withContext(Dispatchers.Main) { onReach(took) }
            return@launch
        }
        val outcome = broadcastConfirmed(event, plan.confirmed)
        onBroadcastOutcome?.let { withContext(Dispatchers.Main) { it(outcome) } }
    }
}

/**
 * Sends [pubkey]'s newest signed kind 10002 as it is (nothing is signed) to
 * the profile indexers that don't have it, so clients that look a person's
 * relays up there find where their profile is.
 */
internal fun NostrService.sendRelayListToIndexersImpl(pubkey: String) {
    if (pubkey.isEmpty()) return
    scope.launch(Dispatchers.IO) {
        val lookup = try {
            lookupNewestReplaceable(10002, pubkey, ProfileIndexers.lookupRelays(
                outboxRelays.value[pubkey].orEmpty() + relayLists.value[pubkey].orEmpty()))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Relay list lookup for indexers failed: ${e.message}")
            return@launch
        }
        val list = lookup.event?.takeIf { it.pubkey == pubkey && it.kind == 10002 } ?: return@launch
        ProfileIndexers.missingFrom(lookup.from).forEach { fireAndForgetPublish(list, it) }
    }
}
