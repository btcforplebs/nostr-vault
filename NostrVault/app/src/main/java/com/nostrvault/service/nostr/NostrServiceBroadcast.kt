package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.json.*
import kotlin.concurrent.withLock
import com.nostrvault.service.NostrService.Companion.TAG
import com.nostrvault.relay.DMInbox
import com.nostrvault.relay.blastrRelaysForAuthor
import com.nostrvault.relay.ownRelayBlasts
import com.nostrvault.service.NostrService.Companion.isLoopbackRelay

    /**
     * Sends [event] to [relays] and reports a single outcome. When every relay
     * refuses or times out it tries again, a little later each time, before
     * giving up: a slow relay shouldn't read as a failed post.
     */
    internal suspend fun NostrService.broadcastConfirmed(event: NostrEvent, relays: List<String>): BroadcastTally.Outcome {
        val targets = relays.filter { isValidRelayUrl(it) }
        for (attempt in 0 until 3) {
            if (attempt > 0) delay(if (attempt == 1) 3_000L else 8_000L)
            if (broadcastOnceConfirmed(event, targets) == BroadcastTally.Outcome.ACCEPTED) {
                return BroadcastTally.Outcome.ACCEPTED
            }
        }
        return BroadcastTally.Outcome.REFUSED
    }

    /**
     * One pass over [relays]. Returns as soon as the outcome is decided; the
     * sends to slower relays keep going in [scope] so they still get the post.
     */
    private suspend fun NostrService.broadcastOnceConfirmed(event: NostrEvent, relays: List<String>): BroadcastTally.Outcome {
        val tally = BroadcastTally(relays.size)
        tally.outcome?.let { return it }
        val decided = CompletableDeferred<BroadcastTally.Outcome>()
        for (relayUrl in relays) {
            scope.launch(Dispatchers.IO) {
                val (ok, message) = try {
                    publishAwaitingOk(event, relayUrl, timeoutMs = 10_000)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    false to "connection failed"
                }
                tally.record(relayUrl, ok, message)?.let { decided.complete(it) }
            }
        }
        return decided.await()
    }

    /**
     * Sends [event] to [relayUrl] in the background, without the caller
     * waiting. The socket stays open until the relay answers: nos.lol,
     * relay.primal.net, nostr.mom and relay.nostr.net drop an event whose
     * socket closes right after it (measured 2026-10-25: 0 of 4 kept it
     * when closed straight after sending, 4 of 4 when the OK was awaited).
     * With [gate], it also holds a permit of [gate] while it sends.
     */
    internal fun NostrService.fireAndForgetPublish(event: NostrEvent, relayUrl: String, gate: Semaphore? = null) {
        if (!isValidRelayUrl(relayUrl)) return
        scope.launch(Dispatchers.IO) {
            gate?.acquire()
            try { tempClientSemaphore.withPermit {
                val (ok, message) = try {
                    publishAwaitingOk(event, relayUrl, timeoutMs = 10_000)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    false to (e.message ?: "connection failed")
                }
                if (!ok) Log.w(TAG, "Send to $relayUrl not accepted: $message")
            } } finally {
                gate?.release()
            }
        }
    }

    /**
     * Publish an event to local relay + smart broadcast to target relays.
     * With [onBroadcastOutcome], the Blastr broadcast waits for relay `OK`s and
     * reports once: accepted when one relay takes it, refused when none does
     * after the retries (see [broadcastConfirmed]). Called on the main thread.
     * With a vault on the mesh ([VaultPublishHandoff]) the vault may send it
     * instead ([postThroughVault]).
     */
    internal fun NostrService.postEventImpl(event: NostrEvent, onBroadcastOutcome: ((BroadcastTally.Outcome) -> Unit)? = null, onReach: ((List<String>) -> Unit)? = null) {
        val eventJson = serializeEvent(event)
        stampOwnRelayListPost(event)

        val config = configStore.config.value
        // This phone's relay and the owner's vault blast on the owner's list: only for an event that goes out on the
        // owner's lists (Tron review of #3944, M1/M2). Another account's note is stored here second-hand and sent by
        // the app alone, on its own list.
        val authorNpub = hexToNpub(event.pubkey)
        val ownRelayBlasts = authorNpub?.let(config::ownRelayBlasts) ?: config.accountNpubs.isEmpty()
        if (ownRelayBlasts) VaultPublishHandoff.target(config)?.let { vault ->
            // Only a regular note whose author's own relays are known now: anything else goes as before, no hold.
            VaultPublishHandoff.authorPlan(event.kind, _outboxRelays.value[event.pubkey], config.blastrRelaysForAuthor(authorNpub))?.let { plan ->
                postThroughVault(event, eventJson, vault, plan, onBroadcastOutcome)
                return
            }
        }

        // 0. The owner's home vault on the mesh, which passes it on to the
        //    regular relays too. Queued while it is out of reach.
        homeVault.offerEvent(event.id, event.pubkey, eventJson)

        // 1. Post to local relay: it blasts on the owner's list, so another account's note only gets a stored copy.
        if (ownRelayBlasts) {
            postToLocalRelay(eventJson)
        } else {
            config.nostrURL?.let { localUrl ->
                scope.launch(Dispatchers.IO) { VaultPublishHandoff.storeLocally(localUrl, event.id, eventJson) }
            }
        }

        // 2. Smart broadcast based on event kind and target.
        scope.launch(Dispatchers.IO) {
            // The author's own relays first: inbox copies queue for the same
            // temp sockets and must not hold up the author's fan-out.
            blastToAuthorRelays(event, onBroadcastOutcome, onReach)
            sendToRecipients(event)
        }
    }

    /**
     * Writes [eventJson] to this phone's relay on its normal socket: the relay
     * stores it and blasts it to its broadcast list (and retries).
     */
    internal fun NostrService.postToLocalRelay(eventJson: String) {
        scope.launch(Dispatchers.IO) {
            val localUrl = configStore.config.value.nostrURL
            if (localUrl != null) {
                // The feed's open socket to it first: rebuilding the posting
                // socket when it wasn't CONNECTED left one more open each time.
                val sent = WebSocketClient.lend(localUrl)?.send("[\"EVENT\",$eventJson]") == true
                if (!sent) {
                    val client = clients[normalizeRelayUrl(localUrl)]
                        ?: connectToRelay(localUrl, onMessage = {})
                    client?.send("[\"EVENT\",$eventJson]")
                }
            }
        }
    }

    /**
     * The author's own write relays (kind 10002) and Blastr: they decide
     * "Posted"; see PublishTargets.
     */
    internal suspend fun NostrService.blastToAuthorRelays(
        event: NostrEvent,
        onBroadcastOutcome: ((BroadcastTally.Outcome) -> Unit)?,
        onReach: ((List<String>) -> Unit)? = null,
    ) {
        val plan = PublishTargets.plan(authorWriteRelays(event), authorBlastrRelays(event))
        // A profile also goes to the profile indexers, so none keeps serving the old one.
        val indexers = ProfileIndexers.extraTargets(event.kind, plan.all)
        if (onReach != null && event.kind == 0) {
            sendTracked(event, plan, indexers, onBroadcastOutcome, onReach)
            return
        }
        sendConfirmed(event, plan.confirmed, onBroadcastOutcome)
        plan.alsoSend.forEach { fireAndForgetPublish(event, it) }
        indexers.forEach { fireAndForgetPublish(event, it) }
    }

    /**
     * The write relays [event] goes out on: its author's account's, never the active one's when they differ
     * (Tron review of #3944, M4; [blastrRelaysForAuthor]).
     */
    internal fun NostrService.authorBlastrRelays(event: NostrEvent): List<String> =
        configStore.config.value.blastrRelaysForAuthor(hexToNpub(event.pubkey))

    /**
     * Sends [event] to the relays that decide "Posted" ([PublishTargets.Plan.confirmed]): with
     * [onBroadcastOutcome], waiting for their OKs ([broadcastConfirmed]) and reporting once.
     */
    internal fun NostrService.sendConfirmed(event: NostrEvent, relays: List<String>, onBroadcastOutcome: ((BroadcastTally.Outcome) -> Unit)?) {
        if (onBroadcastOutcome == null) {
            relays.forEach { fireAndForgetPublish(event, it) }
            return
        }
        scope.launch {
            val outcome = broadcastConfirmed(event, relays)
            withContext(Dispatchers.Main) { onBroadcastOutcome(outcome) }
        }
    }

    /**
     * The reader side, never held for a vault: every tagged person's inbox
     * relays ([sendToInboxes]), and a DM relay list's (10050) DM relays, where
     * senders look for it (iOS #224). A profile (kind 0) has none.
     */
    internal fun NostrService.sendToRecipients(event: NostrEvent) {
        if (event.kind == 0) return
        sendToInboxes(event)
        DMInbox.extraBroadcastRelays(event.kind, event.tags, authorBlastrRelays(event))
            .filter { !isLoopbackRelay(it) }
            .forEach { fireAndForgetPublish(event, it) }
    }

    /**
     * The write relays in [event]'s author's kind 10002, or null when none is
     * known. A relay list being posted names its own. Not loaded yet (a fresh
     * install, or an account made in another app): looked up first, briefly,
     * so the note doesn't go only to the app's relays.
     */
    internal suspend fun NostrService.authorWriteRelays(event: NostrEvent): List<String>? {
        if (event.kind == 10002) return profileRepository.parseRelayListTags(event.tags).second
        _outboxRelays.value[event.pubkey]?.let { return it }
        val list = try {
            fetchNewestReplaceable(kind = 10002, pubkey = event.pubkey, alsoAsk = NostrService.PROFILE_RELAYS, timeoutMs = 4_000)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Own relay list lookup failed: ${e.message}")
            null
        } ?: return null
        parseRelayListEvent(list.pubkey, list.tags, list.createdAt)
        return profileRepository.parseRelayListTags(list.tags).second
    }

    /**
     * Also send [event] to [relayUrl], e.g. diVine's relay for a diVine, and
     * wait for its OK. Returns whether it accepted and its message; a relay
     * that never answers within [timeoutMs] counts as not accepted.
     */
    internal suspend fun NostrService.publishAwaitingOkImpl(event: NostrEvent, relayUrl: String, timeoutMs: Long = 15_000): Pair<Boolean, String> {
        if (!isValidRelayUrl(relayUrl)) return false to "bad relay address"
        val eventJson = serializeEvent(event)
        // On the feed's open socket to the relay when it has one, else the
        // lookup pool's, which stays open a little for the next send. Either
        // way the socket outlives the OK (relays drop an event whose socket
        // closes right after it; see fireAndForgetPublish).
        return withContext(Dispatchers.IO) {
            lookupPool.publish(relayUrl, event.id, eventJson, timeoutMs)
        }
    }

    /**
     * Sends [pubkey]'s newest profile (kind 0), exactly as already signed, to
     * [relayUrl] in the background. diVine's search and author pages only know
     * profiles that reach its own relay, which otherwise happens only for
     * people who have used the diVine app. Nothing is signed, so no signer prompt.
     */
    internal fun NostrService.sendProfileToImpl(pubkey: String, relayUrl: String) {
        scope.launch {
            val profile = fetchNewestReplaceable(kind = 0, pubkey = pubkey, alsoAsk = emptyList()) ?: return@launch
            publishFireAndForget(profile, listOf(relayUrl))
        }
    }

    /**
     * Also send [event] to [relays] without waiting for their answers, e.g. the
     * relays a poll names for its votes (iOS broadcastRawEvent extraRelays).
     */
    internal fun NostrService.publishFireAndForgetImpl(event: NostrEvent, relays: List<String>) {
        relays.filter { isValidRelayUrl(it) && !isLoopbackRelay(it) }
            .forEach { fireAndForgetPublish(event, it) }
    }
