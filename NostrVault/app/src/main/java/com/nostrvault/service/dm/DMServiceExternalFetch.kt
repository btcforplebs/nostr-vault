package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.util.UUID
import com.nostrvault.service.DMService.Companion.EXTERNAL_FETCH_LIMIT
import com.nostrvault.service.DMService.Companion.EXTERNAL_FETCH_MAX_RELAYS
import com.nostrvault.service.DMService.Companion.GIFT_WRAP_BACKDATE_SECONDS
import com.nostrvault.service.DMService.Companion.LIVE_EXTERNAL_MAX_RELAYS
import com.nostrvault.service.DMService.Companion.MAX_PAGES
import com.nostrvault.service.DMService.Companion.TAG

    // ══════════════════════════════════════════════════════════════════
    // External relay fetching
    // ══════════════════════════════════════════════════════════════════

    /**
     * Reads what's new on every relay that may hold your messages, then goes on
     * with the one full look back ([DMReadMarks]) where it isn't done yet.
     */
    fun DMService.fetchFromExternalRelays() {
        scope.launch(Dispatchers.IO) {
            val generation = switchGeneration
            // Not before the saved inbox is in memory: the marks belong to it.
            val marks = readMarks.await()
            val ownerHex = nostrService.activeHexPubkey
            if (ownerHex.isBlank() || switchGeneration != generation) return@launch
            for (relayUrl in externalFetchRelays(ownerHex)) {
                launch { readExternalRelay(relayUrl, ownerHex, marks, generation) }
            }
            readOwnListRelays(ownerHex, marks, generation)
        }
    }

    /**
     * After an account switch: the same read as when the app opens, or only the last week's messages
     * would come ([connectToExternalDMRelays]). The account's own relay lists are often looked up just
     * after the switch, so a relay that joins later is read then.
     */
    internal fun DMService.readAfterSwitch() {
        val generation = switchGeneration
        val ownerHex = loadedCacheKey ?: return
        switchReadJob?.cancel()
        switchReadJob = scope.launch(Dispatchers.Default) {
            var known: Set<String>? = null
            combine(configStore.config, nostrService.dmRelayLists, nostrService.relayLists) { _, _, _ ->
                externalFetchRelays(ownerHex).map(DMReadAuth::relayKey).toSet()
            }.distinctUntilChanged().takeWhile { switchGeneration == generation }.collect { relays ->
                val before = known
                known = before.orEmpty() + relays
                if (before == null || !before.containsAll(relays)) fetchFromExternalRelays()
            }
        }
    }

    /**
     * One relay's read for one loaded inbox. A read cut off by a switch away and back must not
     * stand in for the new one, so the inbox's [generation] is part of it.
     */
    internal fun readKey(generation: Int, ownerHex: String, relayUrl: String) = "$generation|$ownerHex|${DMReadAuth.relayKey(relayUrl)}"

    /**
     * Where the external DM read looks. Falls back to configured DM relays + Read
     * relays so a fetch still happens when our own kind 10050/10002 isn't cached
     * yet (e.g. a fresh setup or an account that never published a relay list).
     * DM inbox relays first, so a long Read list can't push them past the cap
     * (iOS #1506). Every relay here is the account's own, so each may get an AUTH.
     */
    internal fun DMService.externalFetchRelays(ownerHex: String): List<String> {
        val dmRelays = nostrService.dmRelayLists.value[ownerHex] ?: emptyList()
        val inboxRelays = nostrService.relayLists.value[ownerHex] ?: emptyList()
        val configured = ownDMInboxRelays(ownerHex)
        val read = configStore.config.value.readRelays
        return DMReadAuth.fetchRelays(listOf(configured, dmRelays, inboxRelays, read), EXTERNAL_FETCH_MAX_RELAYS)
    }

    /**
     * The relay page's "Sign in now" for a DM read relay (Logen 2026-11-30:
     * button-only for bunker and Amber accounts): one read of [url] that signs
     * in once, asking the signer if need be. False when [url] isn't one the
     * DM read uses.
     */
    internal fun DMService.signInNowForDmRead(url: String): Boolean {
        val ownerHex = nostrService.activeHexPubkey
        if (ownerHex.isBlank()) return false
        val key = DMReadAuth.relayKey(url)
        val relayUrl = externalFetchRelays(ownerHex).firstOrNull { DMReadAuth.relayKey(it) == key } ?: return false
        DMReadAuth.approveOnce(ownerHex, relayUrl)
        val generation = switchGeneration
        scope.launch(Dispatchers.IO) { readExternalRelay(relayUrl, ownerHex, readMarks.await(), generation, tapped = true) }
        return true
    }

    /**
     * One pass on [relayUrl]: everything new since the last complete read, then
     * the look back. A pass already reading what's new there makes this one
     * unnecessary (a foreground and a refresh close together); a "Sign in now"
     * tap waits its turn instead, or the tap would do nothing.
     */
    private suspend fun DMService.readExternalRelay(
        relayUrl: String, ownerHex: String, marks: DMReadMarks, generation: Int, tapped: Boolean = false,
    ) {
        val busy = readKey(generation, ownerHex, relayUrl)
        while (!relaysBeingRead.add(busy)) {
            if (!tapped) return
            delay(200)
        }
        noteOlder(ownerHex, marks, generation)
        var held = true
        fun release() { if (held) { held = false; relaysBeingRead.remove(busy) } }
        try {
            withRelayReader(relayUrl, ownerHex, generation) { reader ->
                val startedAt = System.currentTimeMillis() / 1000
                val since = marks.since(relayUrl)
                val complete = coroutineScope {
                    DMStream.entries.map { async { readNew(reader, it, ownerHex, since, generation) } }.awaitAll().all { it }
                }
                if (complete && saveWhatWasRead(generation)) marks.readUpTo(relayUrl, startedAt)
                release()
                if (complete) readOlder(reader, relayUrl, ownerHex, marks, generation)
            }
        } finally {
            release()
            noteOlder(ownerHex, marks, generation)
        }
    }

    /** Runs [block] on a connection to [relayUrl]; false when it couldn't be reached or [block] failed. */
    private suspend fun DMService.withRelayReader(
        relayUrl: String, ownerHex: String, generation: Int, block: suspend (DMRelayReader) -> Unit,
    ): Boolean = coroutineScope {
        val client = dialDmRelay(relayUrl, this)
        val auth = newReadAuthLink(relayUrl, ownerHex)
        val reader = DMRelayReader(client, auth) { routeReadAuthFrame(it, auth, client) }
        // Listening before the dial, and cancelled after: a collector never ends by itself.
        val collector = launch(Dispatchers.Default, CoroutineStart.UNDISPATCHED) {
            client.messages.collect { if (switchGeneration == generation) reader.receive(it) }
        }
        try {
            if (!reader.connect()) return@coroutineScope false
            block(reader)
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "External DM fetch from $relayUrl failed: ${e.message}")
            false
        } finally {
            client.disconnect()
            collector.cancel()
        }
    }

    /** Everything [stream] holds since [since], page by page. True when the relay answered to the end. */
    private suspend fun DMService.readNew(
        reader: DMRelayReader, stream: DMStream, ownerHex: String, since: Long, generation: Int,
    ): Boolean {
        // A gift wrap's created_at is up to 2 days before it was sent.
        val from = if (stream == DMStream.WRAPS) since - GIFT_WRAP_BACKDATE_SECONDS else since
        val cursor = DMPageCursor(since = from)
        repeat(MAX_PAGES) {
            if (cursor.finished) return true
            val events = reader.page(cursor.filter(stream.match(ownerHex), EXTERNAL_FETCH_LIMIT)) ?: return false
            if (!takeIn(events, generation)) return false
            cursor.take(events)
        }
        return cursor.finished
    }

    /**
     * The one full look back on [relayUrl]: every message to or from you it
     * still holds, from the newest down. Each page is saved before the mark
     * moves past it, so a kill or a dropped line costs one page read twice,
     * never a message.
     */
    private suspend fun DMService.readOlder(
        reader: DMRelayReader, relayUrl: String, ownerHex: String, marks: DMReadMarks, generation: Int,
    ) {
        val busy = readKey(generation, ownerHex, relayUrl)
        if (marks.isDone(relayUrl) || !relaysLookedBack.add(busy)) return
        try {
            for (stream in DMStream.entries) {
                val at = marks.of(relayUrl)
                if (stream.key in at.done) continue
                val cursor = DMPageCursor(until = at.older[stream.key])
                var pages = 0
                while (!cursor.finished) {
                    if (pages++ >= MAX_PAGES) return
                    val events = whenSignerHasRoom {
                        reader.page(cursor.filter(stream.match(ownerHex), EXTERNAL_FETCH_LIMIT))
                            ?.takeIf { takeIn(it, generation) && saveWhatWasRead(generation) }
                    } ?: return
                    cursor.take(events)
                    cursor.until?.takeIf { !cursor.finished }?.let { marks.older(relayUrl, stream, it) }
                }
                marks.finished(relayUrl, stream)
            }
            Log.i(TAG, "Read all older messages on $relayUrl")
        } finally {
            relaysLookedBack.remove(busy)
        }
    }

    /**
     * Files a page's events, oldest first. True once each is opened, or, with a
     * signer, waiting in the queue that is saved with the account
     * ([enqueuePendingDecrypt]). False when they can't be kept: no key here, or
     * another account by now.
     */
    private suspend fun DMService.takeIn(events: List<JsonObject>, generation: Int): Boolean {
        for (event in events.sortedBy { createdAt(it) ?: 0L }) {
            if (!isInboxOf(generation) || dmCryptoMode() == DMCrypto.NONE) return false
            handleExternalDmEvent(event, generation)
        }
        return isInboxOf(generation) && dmCryptoMode() != DMCrypto.NONE
    }

    /** The inbox and the signer's queue go to disk before a mark says they were read. */
    private fun DMService.saveWhatWasRead(generation: Int): Boolean {
        if (switchGeneration != generation) return false
        return writeCacheNow() && writePendingQueueNow() && switchGeneration == generation
    }

    /** A complete page, in the order it came. */
    private fun DMPageCursor.take(events: List<JsonObject>) {
        for (event in events) arrived(event.dmId() ?: continue, createdAt(event) ?: continue)
        pageEnded()
    }

    private fun createdAt(event: JsonObject): Long? = (event["created_at"] as? JsonPrimitive)?.longOrNull

    /**
     * A DM read's NIP-42 link: signs by itself only with the key in the app
     * ([RelayAuthResponder.signsSilently]); a bunker or Amber account signs only
     * on a "Sign in now" tap ([DMReadAuth.takeApproval]).
     */
    private fun newReadAuthLink(url: String, ownerHex: String): DMReadAuthLink {
        val tapped = DMReadAuth.takeApproval(ownerHex, url)
        return DMReadAuthLink(url, ownerHex, DMReadAuth.mayAuth(ownerHex, url), RelayAuthResponder.signsSilently(), tapped)
    }

    /**
     * The look back on relays of your published list (kind 10002) that the
     * regular read doesn't cover: before the DM inbox list (#212) a sent copy
     * could go there, and other apps still write to them. Looked up fresh, as the
     * saved list can be long out of date. Once per loaded inbox until all of them
     * have been read; a launch without network tries again.
     */
    private suspend fun DMService.readOwnListRelays(ownerHex: String, marks: DMReadMarks, generation: Int) {
        val tried = "$generation|$ownerHex"
        if (marks.ownListRead || !ownListTried.add(tried)) return
        try {
            val fresh = nostrService.fetchNewestReplaceable(10002, ownerHex, ownDMInboxRelays(ownerHex))
            if (fresh == null || switchGeneration != generation) { ownListTried.remove(tried); return }
            val covered = externalFetchRelays(ownerHex).map(DMReadAuth::relayKey).toSet()
            val relays = DMReadAuth.fetchRelays(
                listOf(fresh.tags.filter { it.size >= 2 && it[0] == "r" }.map { it[1] }), Int.MAX_VALUE,
            ).filter { DMReadAuth.relayKey(it) !in covered }
            coroutineScope {
                relays.forEach { url ->
                    launch { withRelayReader(url, ownerHex, generation) { readOlder(it, url, ownerHex, marks, generation) } }
                }
            }
            if (switchGeneration == generation && relays.all(marks::isDone)) marks.ownListRead = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Look back on the account's own relays failed: ${e.message}")
        }
    }

    /**
     * AUTH, CLOSED and OK from a DM-reading relay go to its NIP-42 answer
     * ([DMReadAuth]): sign a kind 22242 as the account being read (key, bunker
     * or Amber, through [NostrService.signEventAsync]), send it, and once the
     * relay accepts it ask again.
     */
    private fun DMService.routeReadAuthFrame(frame: JsonArray, auth: DMReadAuthLink, client: RelayConnection) {
        if (auth.account != nostrService.activeHexPubkey) return
        applyReadAuth(auth.receive(frame), auth, client)
    }

    private fun DMService.applyReadAuth(step: DMReadAuth.Step, auth: DMReadAuthLink, client: RelayConnection) {
        RelayStatusRecorder.dmReadAuth(auth.url, step)
        // The signer can answer after a switch: that says nothing about the account on screen now.
        if (auth.account == nostrService.activeHexPubkey) noteDmSignIn(auth.url, step, auth.tapped)
        when (step) {
            DMReadAuth.Step.None -> Unit
            is DMReadAuth.Step.Ask -> Log.d(TAG, "DM read: ${auth.url} asks to sign in; waiting for Sign in now")
            is DMReadAuth.Step.Sign -> scope.launch(Dispatchers.IO) {
                val signed = signDmReadAuth(nostrService, auth.url, step.challenge, auth.account, silentOnly = !auth.tapped)
                if (signed == null) {
                    applyReadAuth(auth.signFailed(), auth, client)
                } else {
                    auth.authSent(signed.id)
                    client.send("[\"AUTH\",${serializeEvent(signed)}]")
                }
            }
            is DMReadAuth.Step.Resend -> {
                Log.d(TAG, "DM read AUTH accepted by ${auth.url}: asking again (${step.reqs.size})")
                auth.markResent()
                step.reqs.forEach { client.send(it) }
            }
            is DMReadAuth.Step.GiveUp -> {
                Log.d(TAG, "DM read AUTH given up for ${auth.url}: ${step.why}")
                DMReadAuth.giveUp(auth.account, auth.url)
            }
        }
    }

    private suspend fun DMService.handleExternalDmMessage(message: String, generation: Int) {
        try {
            val parsed = json.parseToJsonElement(message).jsonArray
            if (parsed.size < 3 || parsed[0].jsonPrimitive.contentOrNull != "EVENT") return

            handleExternalDmEvent(parsed[2].jsonObject, generation)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {}
    }

    private suspend fun DMService.handleExternalDmEvent(eventObj: JsonObject, generation: Int) {
        try {
            when (eventObj["kind"]?.jsonPrimitive?.intOrNull) {
                1059 -> handleIncomingGiftWrap(eventObj, generation, fromExternal = true)
                4 -> handleIncomingNIP04(eventObj, generation, fromExternal = true)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "A message from a relay could not be read: ${e.message}") // malformed: nothing to keep
        }
    }

    // ══════════════════════════════════════════════════════════════════
    // Live external DM subscription (real-time inbound from public relays)
    // ══════════════════════════════════════════════════════════════════

    /**
     * The PUBLIC relays to keep persistent DM subscriptions on: the relays we
     * advertise in our kind 10050 (where senders deliver to us), plus our cached
     * NIP-65 inbox relays and Read relays as fallbacks. Loopback excluded.
     */
    private fun DMService.liveExternalRelaySet(ownerHex: String): List<String> {
        val advertised = nostrService.dmRelayLists.value[ownerHex] ?: emptyList()
        val inbox = nostrService.relayLists.value[ownerHex] ?: emptyList()
        val configured = ownDMInboxRelays(ownerHex)
        val read = configStore.config.value.readRelays
        return (configured + advertised + inbox + read)
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.contains("localhost") && !it.contains("127.0.0.1") }
            .distinct()
            .take(LIVE_EXTERNAL_MAX_RELAYS)
    }

    /**
     * Opens persistent subscriptions to our public DM relays for both NIP-17
     * (kind 1059) and NIP-04 (kind 4) inbound DMs. The underlying WebSocketClient
     * auto-reconnects with backoff; we (re)send the REQ filters on every CONNECTED.
     */
    internal fun DMService.connectToExternalDMRelays(generation: Int) {
        // Tear down any previous live subscriptions first.
        liveExternalClients.forEach { it.disconnect() }
        liveExternalClients.clear()
        externalListenerJobs.cancelAll()

        val ownerHex = nostrService.activeHexPubkey
        if (ownerHex.isBlank()) return

        val relays = liveExternalRelaySet(ownerHex)
        if (relays.isEmpty()) return

        // Bound the initial backlog to a week; live events stream after EOSE. Anything older
        // is the paged read's (fetchFromExternalRelays), which knows how far each relay was read.
        // Dedup (seenGiftWrapIds for decrypts, injectedDmIds for relay writes)
        // absorbs overlap on reconnect.
        val since = System.currentTimeMillis() / 1000 - (7 * 24 * 60 * 60)

        Log.d(TAG, "Opening live DM subscriptions on ${relays.size} external relays")

        for (relayUrl in relays) {
            // The DM live socket: keeps redialling in the background.
            val client = WebSocketClient(url = relayUrl, scope = scope, keepUpInBackground = true, answersAuth = true)
            liveExternalClients.add(client)
            val subId = "dm-live-${UUID.randomUUID().toString().take(8)}"

            // (Re)subscribe on every (re)connect so the filters survive drops.
            externalListenerJobs += scope.launch {
                client.connectionState.collect { state ->
                    if (switchGeneration != generation) return@collect
                    if (state == WebSocketClient.ConnectionState.CONNECTED) {
                        client.send("[\"REQ\",\"$subId-17\",{\"kinds\":[1059],\"#p\":[\"$ownerHex\"],\"since\":$since}]")
                        client.send("[\"REQ\",\"$subId-04in\",{\"kinds\":[4],\"#p\":[\"$ownerHex\"],\"since\":$since}]")
                        client.send("[\"REQ\",\"$subId-04out\",{\"kinds\":[4],\"authors\":[\"$ownerHex\"],\"since\":$since}]")
                    }
                }
            }

            externalListenerJobs += scope.launch {
                client.messages.collect { msg ->
                    if (switchGeneration != generation) return@collect
                    // On scope: see connectToLocalChatRelay.
                    scope.launch(Dispatchers.Default) {
                        handleExternalDmMessage(msg, generation)
                    }
                }
            }

            client.connect()
        }
    }

/**
 * A kind 22242 for [url] signed as [account], or null when the signer won't
 * sign or the active account is no longer [account] (proving the wrong
 * identity would tie two accounts together for the relay).
 *
 * silentOnly unless the user tapped "Sign in now": a read on foreground and
 * pull-to-refresh, with nobody asking, must never open Amber's approval screen
 * (a bunker or Amber account doesn't even get here without a tap, see
 * DMReadAuth.signsByItself). A signer that can't sign gets null, and the relay
 * is given up on for the session (DMReadAuth.signFailed). DMReadAuthSignTest pins this.
 */
internal suspend fun signDmReadAuth(
    nostrService: NostrService,
    url: String,
    challenge: String,
    account: String,
    silentOnly: Boolean = true,
): NostrEvent? {
    if (account.isEmpty() || nostrService.activeHexPubkey != account) return null
    val auth = runCatching {
        nostrService.signEventAsync(
            kind = 22242, content = "",
            tags = listOf(listOf("relay", url), listOf("challenge", challenge)),
            silentOnly = silentOnly,
        )
    }.getOrNull() ?: return null
    if (auth.pubkey != account || nostrService.activeHexPubkey != account) return null
    return auth
}
