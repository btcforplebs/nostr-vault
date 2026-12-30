package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import com.nostrvault.service.DMService.Companion.PERIODIC_SYNC_INTERVAL_MS
import com.nostrvault.relay.vaultAuthRelayTag
import com.nostrvault.service.DMService.Companion.TAG

    /**
     * The /chat relay's login while Amber won't sign it silently (#2901). Every /chat connection asks for one, so an
     * automatic login never opens Amber: it waits here for the user's tap ([signInToChat]).
     */
    internal class ChatSignIn {
        val waiting = MutableStateFlow(false)
        /** The open /chat connection's challenge; null when there is none. A login signed for an older one is not sent. */
        @Volatile var challenge: String? = null
        /** A tap's Amber screen is open: one at a time. */
        val asking = java.util.concurrent.atomic.AtomicBoolean(false)

        fun clear() {
            challenge = null
            waiting.value = false
        }
    }

    /** Saves the old account's inbox under its own key, then starts the new one's. */
    internal fun DMService.switchAccount() {
        saveJob?.cancel()
        unsavedSince = 0L
        pendingSaveJob?.cancel()
        val oldKey = loadedCacheKey
        val conversations = _conversations.value
        val inboxLoaded: Boolean
        val queueLoaded: Boolean
        val pending: List<JsonObject>
        synchronized(switchLock) {
            // From here on nothing that was under way for the old account is filed or saved any more.
            switchGeneration++
            // Still being read: the files are more complete than memory.
            inboxLoaded = !cacheLoading
            queueLoaded = !restoringPending
            cacheLoading = true
            restoringPending = true
            pending = signerQueueToSave()
        }
        val earlierSave = switchSaveJob
        switchSaveJob = scope.launch(Dispatchers.IO) {
            // Whoever waits for this one also waits for the switch before it.
            earlierSave?.join()
            if (oldKey != null) synchronized(cacheWriteLock) {
                // The old account's undecrypted backlog belongs to its own
                // file; startListening is about to clear the queue. What left
                // the queue is in the inbox, so without that the file stays.
                val inboxSaved = inboxLoaded && writeCache(oldKey, conversations)
                if (inboxSaved && queueLoaded) writePendingQueue(oldKey, pending)
            }
        }

        reactions.close()
        _conversations.value = emptyList()
        seenGiftWrapIds.clear()
        injectedDmIds.clear()
        openedMessages.clear()
        sentSelfWrapIds.clear()
        quietRepeatWraps.clear()
        visibleConversation = null
        warnedNoDmKey.set(false)
        relaysNeedingSignIn.value = emptySet()
        signerRefusedSignIn.value = emptySet()
        olderMessages.value = com.nostrvault.data.model.ChatOlder.MAYBE
        startListening()
        readAfterSwitch()
    }

    fun DMService.startListening() {
        hasStarted = true
        val generation = synchronized(switchLock) {
            // Drop any pending decrypts queued for a previous account/generation.
            pendingDecryptQueue.clear()
            queuedDecryptIds.clear()
            ++switchGeneration
        }
        injectionQueue.clear()
        chatAuthEventId = null
        chatSignIn.clear()
        _pendingDecryptCount.value = 0
        _decryptBlocked.value = false
        lastBlockedSize = -1
        bunkerFollowUp?.cancel()
        bunkerTries.forget()
        tooBigForSigner.value = 0
        setAsideForSigner.value = 0
        chatResubJob?.cancel()

        // Then the signer backlog, so a restart does not depend on a relay
        // re-serving those wraps.
        loadCachedConversations(generation)
        connectToLocalChatRelay(generation)
        connectToLocalNip04Relay(generation)
        // Persistent subscriptions to our public DM relays so inbound replies
        // arrive in real-time (the local sockets only see DMs already in the DB).
        connectToExternalDMRelays(generation)
        startPeriodicSync()
    }

    // ══════════════════════════════════════════════════════════════════
    // Local relay connections
    // ══════════════════════════════════════════════════════════════════

    private fun DMService.connectToLocalChatRelay(generation: Int) {
        val config = configStore.config.value
        val chatUrl = config.localRelayURL("chat") ?: return

        inboxClient?.disconnect()
        chatListenerJobs.cancelAll()
        val client = WebSocketClient(url = chatUrl, scope = scope, trustLocalhost = true)
        inboxClient = client

        chatListenerJobs += scope.launch {
            client.connectionState.collect { state ->
                if (state == WebSocketClient.ConnectionState.CONNECTED) {
                    // NIP-42 AUTH will be needed — handled via AUTH message.
                    // An external relay (e.g. Citrine) may never challenge,
                    // so the AUTH-OK that normally sends the subscription
                    // never comes; subscribe straight away there instead.
                    if (config.useExternalRelay) sendChatNip17Req()
                } else if (inboxClient === client) {
                    // No connection, nothing to log in to: the next one brings its own challenge.
                    chatSignIn.clear()
                }
            }
        }

        chatListenerJobs += scope.launch {
            client.messages.collect { msg ->
                if (switchGeneration != generation) return@collect
                // On scope, not this collector: replacing the socket cancels
                // the collector but must not cut off a message mid-handling.
                scope.launch(Dispatchers.Default) {
                    handleChatRelayMessage(msg, generation)
                }
            }
        }

        client.connect()
    }

    private fun DMService.connectToLocalNip04Relay(generation: Int) {
        val config = configStore.config.value
        val inboxUrl = config.localInboxURL ?: return

        nip04Client?.disconnect()
        nip04ListenerJobs.cancelAll()
        val client = WebSocketClient(url = inboxUrl, scope = scope, trustLocalhost = true)
        nip04Client = client

        nip04ListenerJobs += scope.launch {
            client.connectionState.collect { state ->
                if (state == WebSocketClient.ConnectionState.CONNECTED) {
                    subscribeToNip04(client)
                }
            }
        }

        nip04ListenerJobs += scope.launch {
            client.messages.collect { msg ->
                if (switchGeneration != generation) return@collect
                // On scope, not this collector: replacing the socket cancels
                // the collector but must not cut off a message mid-handling.
                scope.launch(Dispatchers.Default) {
                    handleNip04RelayMessage(msg, generation)
                }
            }
        }

        client.connect()
    }

    private fun DMService.subscribeToNip04(client: WebSocketClient) {
        val ownerHex = nostrService.activeHexPubkey
        val subId = "dm-nip04"
        if (BuildConfig.DEBUG) Log.w(TAG, "DBG: subscribeToNip04 ownerHex=${ownerHex.take(12)} amber=${isAmberMode()}")

        // Incoming NIP-04 DMs
        val inFilter = """{"kinds":[4],"#p":["$ownerHex"]}"""
        client.send("[\"REQ\",\"$subId-in\",$inFilter]")

        // Outgoing NIP-04 DMs (sent by us)
        val outFilter = """{"kinds":[4],"authors":["$ownerHex"]}"""
        client.send("[\"REQ\",\"$subId-out\",$outFilter]")
    }

    /** (Re)send the kind-1059 subscription on the authed /chat socket. */
    internal fun DMService.sendChatNip17Req() {
        // Logged in, or a relay that asks for no login.
        if (chatAuthEventId != null || configStore.config.value.useExternalRelay) chatSignIn.waiting.value = false
        val ownerHex = nostrService.activeHexPubkey
        if (ownerHex.isBlank()) return
        inboxClient?.send("[\"REQ\",\"dm-nip17\",{\"kinds\":[1059],\"#p\":[\"$ownerHex\"]}]")
    }

    /**
     * Retry the /chat kind-1059 subscription on a backoff while the relay's Web of
     * Trust is still warming up (it rejects queries with CLOSED until ~60s after
     * launch). Cancelled as soon as an EOSE confirms the sub was accepted.
     */
    internal fun DMService.scheduleChatResubscribe(generation: Int) {
        if (chatResubJob?.isActive == true) return
        chatResubJob = scope.launch {
            var attempt = 0
            while (isActive && switchGeneration == generation && attempt < 12) {
                delay(12_000)
                if (switchGeneration != generation) return@launch
                attempt++
                if (BuildConfig.DEBUG) Log.w(TAG, "DBG: /chat re-subscribe dm-nip17 attempt=$attempt")
                sendChatNip17Req()
            }
        }
    }

    /**
     * Periodic catch-up safety net while the app is on screen. Runs on the
     * scope's default dispatcher (Main.immediate) so all access to
     * liveExternalClients stays single-threaded; fetchFromExternalRelays()
     * offloads its own heavy work to Dispatchers.IO.
     *
     * In the background it skips: each pass re-asks up to 15 relays for two
     * days of gift wraps, which around the clock came to gigabytes a month.
     * The live sockets still bring new DMs, and coming back to the app runs a
     * catch-up (MainActivity.onStart).
     */
    private fun DMService.startPeriodicSync() {
        periodicSyncJob?.cancel()
        periodicSyncJob = scope.launch {
            while (isActive) {
                delay(PERIODIC_SYNC_INTERVAL_MS)
                val onScreen = androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.currentState
                    .isAtLeast(androidx.lifecycle.Lifecycle.State.STARTED)
                if (onScreen) syncOnForeground()
            }
        }
    }

    // ══════════════════════════════════════════════════════════════════
    // NIP-42 AUTH
    // ══════════════════════════════════════════════════════════════════

    internal fun DMService.handleAuthChallenge(parsed: JsonArray, client: WebSocketClient?) {
        if (parsed.size < 2) return
        val challenge = parsed[1].jsonPrimitive.contentOrNull ?: return
        // The relay repeats a connection's challenge with each refusal; the open Amber screen already answers it.
        if (chatSignIn.asking.get() && chatSignIn.challenge == challenge) return
        if (chatSignIn.challenge != challenge) chatAuthEventId = null
        chatSignIn.challenge = challenge
        scope.launch(Dispatchers.IO) { answerChatChallenge(challenge, client, silentOnly = true) }
    }

    /**
     * Messages' "Sign in": answers the waiting /chat challenge, and Amber may ask. A no leaves the banner up, and
     * nothing asks again until the next tap.
     */
    fun DMService.signInToChat() {
        val challenge = chatSignIn.challenge ?: return
        val client = inboxClient
        if (!chatSignIn.asking.compareAndSet(false, true)) return
        scope.launch(Dispatchers.IO) { answerChatChallenge(challenge, client, silentOnly = false) }
            .invokeOnCompletion { chatSignIn.asking.set(false) }
    }

    /** Signs and sends the /chat login. [silentOnly]: Amber signs it only if it can without its screen. */
    private suspend fun DMService.answerChatChallenge(challenge: String, client: WebSocketClient?, silentOnly: Boolean) {
        val config = configStore.config.value
        // The NIP-42 relay tag must match the chat relay's ServiceURL, not the
        // socket: the app always sets RELAY_URL, so haven-go's relayServiceURL
        // (init.go) answers wss:// even though the socket is plain ws:// on
        // loopback. A ws:// tag failed every owner AUTH, the kind-1059 REQ was
        // never sent, and no DM history held in this phone's relay loaded.
        // vaultAuthRelayTag is the same rule List backups signs with.
        val relayUrl = config.vaultAuthRelayTag(config.localRelayURL("chat") ?: return)

        // After a restart with another account active, only that account's
        // bunker has a session; the owner-forced sign below opens the
        // owner's first (NIP46Service.signEventWithWarmUp), so the AUTH
        // goes out and releases the kind-1059 sub.
        val tags = listOf(
            listOf("relay", relayUrl),
            listOf("challenge", challenge),
        )
        // Use signEventAsync, NOT the sync signEvent: the sync variant resolves
        // a LOCAL secret key (null under Amber/NIP-46), so /chat AUTH silently
        // failed and no kind-1059 subscription was ever sent — locking all
        // NIP-17 (gift-wrapped) DMs out of the local relay. signEventAsync
        // routes kind-22242 through Amber/NIP-46.
        val authEvent = try {
            nostrService.signEventAsync(
                kind = 22242,
                content = "",
                tags = tags,
                forceOwner = true,
                silentOnly = silentOnly,
            )
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (BuildConfig.DEBUG) Log.w(TAG, "DBG: /chat AUTH sign failed: ${e.message}")
            null
        }
        // The socket reconnected or the account switched while the signer answered.
        if (chatSignIn.challenge != challenge) return
        if (!silentOnly) noteSignInAnswer(PHONE_CHAT, signed = authEvent != null)
        if (authEvent == null) {
            // Only Amber has a screen to open; a bunker or a missing key is not helped by this tap.
            // A login already sent on this connection (a repeated challenge) needs none either.
            chatSignIn.waiting.value = chatAuthEventId == null && config.effectiveSigningMode(config.ownerNpub) == "amber"
            return
        }

        val eventJson = serializeEvent(authEvent)
        if (BuildConfig.DEBUG) Log.w(TAG, "DBG: /chat AUTH event=$eventJson")
        // Remember it: the relay's OK for THIS id is what releases the
        // kind-1059 subscription (see handleChatRelayMessage).
        chatAuthEventId = authEvent.id
        client?.send("[\"AUTH\",$eventJson]")
    }
