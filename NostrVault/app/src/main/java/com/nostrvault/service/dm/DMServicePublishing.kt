package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import com.nostrvault.service.DMService.Companion.TAG
import com.nostrvault.service.relayloading.EngineRelayLists
import com.nostrvault.relay.relayListsFor

    // ══════════════════════════════════════════════════════════════════
    // Utilities
    // ══════════════════════════════════════════════════════════════════

    /**
     * Whether the ACTIVE account signs through Amber. Was the owner's global
     * mode, so a second account on Amber decrypted nothing and an Amber owner
     * with a local second account queued DMs it could have read at once.
     */
    internal fun DMService.isAmberMode(): Boolean =
        configStore.config.value.activeSigningMode() == "amber"

    /**
     * The ACTIVE account's secret key, or null when the key is not on this
     * device (Amber, a bunker, or watch-only). This used to resolve the
     * OWNER's key whatever account was active, so a second account's DMs were
     * sealed with the owner's key: the seal's author then contradicted the
     * rumor's, every correct client (this one included — see
     * [NIP17Service.isAuthoredBySealer]) dropped the message, and the wrap tied
     * the second account to the owner key.
     */
    internal fun DMService.resolvePrivateKey(): String? {
        val mode = configStore.config.value.activeSigningMode()
        if (mode == "amber" || mode == "nip46") return null
        return nostrService.resolveSecretKey(forceOwner = false)
    }

    /**
     * [nip17] false: a kind 4, read from their general list, keeps that fallback.
     * A list last checked over a day ago (or never) is looked up first, for
     * [DM_LIST_CHECK_MS] at most; [check] false takes the one held as it is.
     */
    internal suspend fun DMService.fetchRecipientDMRelays(pubkey: String, nip17: Boolean = true, check: Boolean = true): List<String> {
        // Someone else's advertised 127.0.0.1 is OUR machine, so publishing
        // there drops their DM into our own relay — the write succeeds and the
        // message is lost. Older builds advertised exactly that, so such entries
        // are out there and have to be dropped. Filtering can empty a list;
        // falling through to the next source is what stops that from silently
        // delivering nowhere.
        // Of someone else's list only public relays count, your own accounts
        // keep their home relays (DMSendRelays.listed). At most
        // DMSendRelays.MAX of each source.
        val own = EngineRelayLists.others(nostrService, listOf(pubkey)).isEmpty()
        val held = { DMSendRelays.listed(nostrService.dmRelayLists.value[pubkey], own) }
        var stale = check && nostrService.dmRelayBook.needsCheck(pubkey, System.currentTimeMillis() / 1000)
        if (held().isNotEmpty()) {
            if (stale) nostrService.refreshDMRelayList(pubkey, DM_LIST_CHECK_MS)
            stale = false
            held().let { if (it.isNotEmpty()) return it }
        }

        // Not known yet: ask for it and wait, the engine's directory first
        // (lane D-L), instead of a fixed 4 s. The directory's copy can be a
        // day old, so the relays are asked beside it.
        coroutineScope {
            val directory = launch { nostrService.lookupRelayList(pubkey) }
            if (stale) nostrService.refreshDMRelayList(pubkey, DM_LIST_CHECK_MS)
            if (held().isNotEmpty()) directory.cancel()
        }
        val dm = nostrService.dmRelayLists.value[pubkey]
        // Someone else gets their DM relays (kind 10050) only, never their
        // general list or ours: a DM sent where they don't read it is lost
        // (lean decision 6). Empty means "can't reach them" to the caller.
        if (nip17 && !own) return DMSendRelays.listed(dm, own)
        // Your own accounts (your copy) and kind 4 keep the fallbacks.
        return DMSendRelays.pick(
            dmInbox = dm,
            inbox = nostrService.relayLists.value[pubkey],
            ownWrite = configStore.config.value.activeBlastrRelays,
            own = own,
        )
    }

    /**
     * This account's DM inbox list, minus loopback. For the owner that is the
     * published list — the Mac relay's inbox first. Other accounts use the
     * plain DM relays: the owner's Haven inbox only takes DMs for the owner.
     */
    /** The added account whose pubkey is [accountHex]: the active one, else found in the roster. */
    private fun DMService.addedAccountNpub(config: com.nostrvault.relay.HavenConfig, accountHex: String): String? =
        if (accountHex.equals(nostrService.activeHexPubkey, ignoreCase = true)) config.activeOrOwnerNpub()
        else config.accountNpubs.firstOrNull { nostrService.npubToHex(it)?.equals(accountHex, ignoreCase = true) == true }

    internal fun DMService.ownDMInboxRelays(accountHex: String): List<String> {
        val config = configStore.config.value
        // An added account's own DM relays, never the owner's device list (#3939).
        val list = if (accountHex == nostrService.ownerHexPubkey) config.dmInboxRelays
            else addedAccountNpub(config, accountHex)?.let { config.relayListsFor(it).dms }.orEmpty()
        return list.filter { !NostrService.isLoopbackRelay(it) }
    }

    /** A recipient's relay gets a sign-in only for the standard answer; the loose one is read for your own. */
    internal fun asksToSignIn(relayUrl: String, note: String): Boolean =
        AuthRequired.first(note) || (AuthRequired.anywhere(note) && RelayAuthResponder.policy()?.isOwnRelay(relayUrl) == true)

    /**
     * Publishes to a relay that may require NIP-42 AUTH before it accepts a
     * write. A Haven inbox (the Mac relay) rejects with "auth-required" until
     * the sender authenticates, which the plain fire-and-forget publish never
     * noticed. An auth-required rejection is answered with AUTH signed by the
     * sending account — never the owner on another account's behalf, which
     * would tie the accounts together — and, once the relay accepts the AUTH,
     * the event is sent again. (Relays handle each message concurrently, so
     * resending before the AUTH is accepted can lose the race.)
     */
    internal fun DMService.publishAuthenticated(eventJson: String, relayUrl: String, senderHex: String) {
        scope.launch { publishAuthenticatedResult(eventJson, relayUrl, senderHex) }
    }

    /** [publishAuthenticated], waiting for the relay: "accepted", or why it didn't take it. */
    internal suspend fun DMService.publishAuthenticatedResult(eventJson: String, relayUrl: String, senderHex: String): String {
        val eventId = runCatching { json.parseToJsonElement(eventJson).jsonObject["id"]?.jsonPrimitive?.contentOrNull }.getOrNull()
            ?: return "not an event"
        return withContext(Dispatchers.IO) {
            // Its own scope, ended below: a caller waits on this, and must not on a socket job.
            val clientScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
            val client = WebSocketClient(url = relayUrl, scope = clientScope, autoReconnect = false)
            val result = try {
                withTimeoutOrNull(15_000) {
                    val outcome = CompletableDeferred<String>()
                    var challenge: String? = null
                    var authId: String? = null
                    val collector = launch {
                        client.messages.collect { msg ->
                            val arr = runCatching { json.parseToJsonElement(msg).jsonArray }.getOrNull() ?: return@collect
                            when (arr.getOrNull(0)?.jsonPrimitive?.contentOrNull) {
                                "AUTH" -> challenge = arr.getOrNull(1)?.jsonPrimitive?.contentOrNull
                                "OK" -> {
                                    val id = arr.getOrNull(1)?.jsonPrimitive?.contentOrNull
                                    val ok = arr.getOrNull(2)?.jsonPrimitive?.booleanOrNull ?: false
                                    val note = arr.getOrNull(3)?.jsonPrimitive?.contentOrNull ?: ""
                                    if (id != null && id == authId) {
                                        if (ok) client.send("[\"EVENT\",$eventJson]") else outcome.complete("AUTH rejected: $note")
                                    } else if (id == eventId) {
                                        val ch = challenge
                                        when {
                                            ok || note.startsWith("duplicate") -> outcome.complete("accepted")
                                            asksToSignIn(relayUrl, note) && authId == null && ch != null -> {
                                                if (nostrService.activeHexPubkey != senderHex) {
                                                    outcome.complete("account switched before AUTH")
                                                } else {
                                                    val auth = runCatching {
                                                        nostrService.signEventAsync(
                                                            kind = 22242, content = "",
                                                            tags = listOf(listOf("relay", relayUrl), listOf("challenge", ch)),
                                                        )
                                                    }.getOrNull()
                                                    if (auth == null) {
                                                        outcome.complete("could not sign AUTH")
                                                    } else {
                                                        authId = auth.id
                                                        client.send("[\"AUTH\",${serializeEvent(auth)}]")
                                                    }
                                                }
                                            }
                                            else -> outcome.complete("rejected: $note")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    launch {
                        client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                        client.send("[\"EVENT\",$eventJson]")
                    }
                    client.connect()
                    val r = outcome.await()
                    collector.cancel()
                    r
                } ?: "timed out"
            } catch (e: Exception) {
                "failed: ${e.message}"
            } finally {
                client.disconnect()
                clientScope.cancel()
            }
            Log.d(TAG, "DM wrap ${eventId.take(8)} -> $relayUrl: $result")
            result
        }
    }

    /**
     * Sends [eventJson] to [relayUrl] without the caller waiting. The socket
     * stays open until the relay's OK (10 s cap): nos.lol, primal, nostr.mom
     * and relay.nostr.net drop an event whose socket closes right after it
     * (measured 2026-10-25: 0 of 4 kept it, 4 of 4 when the OK was awaited).
     */
    internal fun DMService.fireAndForgetPublish(eventJson: String, relayUrl: String) {
        scope.launch { publishAwaitOk(eventJson, relayUrl) }
    }

    /** [fireAndForgetPublish], waiting for the relay: "accepted", or why it didn't take it. */
    internal suspend fun DMService.publishAwaitOk(eventJson: String, relayUrl: String): String {
        val eventId = runCatching { json.parseToJsonElement(eventJson).jsonObject["id"]?.jsonPrimitive?.contentOrNull }.getOrNull()
            ?: return "not an event"
        return withContext(Dispatchers.IO) {
            // Its own scope, ended below: a caller waits on this, and must not on a socket job.
            val clientScope = CoroutineScope(Dispatchers.IO + SupervisorJob())
            val client = WebSocketClient(url = relayUrl, scope = clientScope, autoReconnect = false)
            val result = try {
                withTimeoutOrNull(10_000) {
                    coroutineScope {
                        // Listen before connecting; the flow does not replay.
                        val answer = async(start = CoroutineStart.UNDISPATCHED) {
                            client.messages.mapNotNull { msg ->
                                val arr = runCatching { json.parseToJsonElement(msg).jsonArray }.getOrNull()
                                if (arr?.getOrNull(0)?.jsonPrimitive?.contentOrNull == "OK" &&
                                    arr.getOrNull(1)?.jsonPrimitive?.contentOrNull == eventId
                                ) {
                                    val ok = arr.getOrNull(2)?.jsonPrimitive?.booleanOrNull ?: false
                                    if (ok) "accepted" else "rejected: ${arr.getOrNull(3)?.jsonPrimitive?.contentOrNull ?: ""}"
                                } else null
                            }.first()
                        }
                        launch {
                            client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                            client.send("[\"EVENT\",$eventJson]")
                        }
                        client.connect()
                        answer.await()
                    }
                } ?: "timed out"
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                "failed: ${e.message}"
            } finally {
                client.disconnect()
                clientScope.cancel()
            }
            if (result != "accepted") Log.w(TAG, "DM send ${eventId.take(8)} -> $relayUrl: $result")
            result
        }
    }

    internal fun DMService.serializeEvent(event: NostrEvent): String = EventPublisher.serializeSignedEvent(event)
