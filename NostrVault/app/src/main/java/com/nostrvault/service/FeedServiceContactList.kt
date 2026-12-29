package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.data.model.*
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.data.remote.sendWhenOpen
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import java.util.UUID
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import com.nostrvault.service.FeedService.Companion.TAG
import com.nostrvault.service.FeedService.PendingFollow
import com.nostrvault.service.FeedService.Companion.CONTACT_LOAD_TIMEOUT_MS
import com.nostrvault.service.FeedService.Companion.CONTACT_NEWEST_GRACE_MS
import java.util.concurrent.ConcurrentHashMap

    internal fun FeedService.queueFollowAction(pubkey: String, follow: Boolean) {
        pendingFollowActions.removeAll { it.pubkey == pubkey }
        pendingFollowActions.add(PendingFollow(pubkey, follow, currentSnapshotKey()))
        // "Following Name…" with a spinner until the list loads, then the
        // outcome in the same pill (iOS addPending). A list that could not be
        // loaded keeps it waiting; the tap is retried, never published blind.
        notificationManager.addPendingFollow(pubkey, profileDisplayName(pubkey), follow)
        if (!_isLoadingContacts.value) scope.launch { loadContactList() }
    }

    /** Applies queued taps only once the real list is known; after a timeout they stay queued. */
    private fun FeedService.applyPendingFollowActions() {
        if (!contactManager.mayPublishFollowList(_hasAttemptedContactLoad.value, _isLoadingContacts.value, contactListConfirmed)) {
            // The load finished without the real list. The taps stay queued
            // (a later load applies them), but the spinner doesn't spin on.
            if (_hasAttemptedContactLoad.value && !_isLoadingContacts.value) {
                pendingFollowActions.forEach {
                    notificationManager.failPendingFollow(it.pubkey, "Couldn't load your follow list. Not changing it.")
                }
            }
            return
        }
        if (pendingFollowActions.isEmpty()) return
        val account = currentSnapshotKey()
        val (actions, dropped) = pendingFollowActions.partition { it.account == account }
        pendingFollowActions.clear()
        dropped.forEach { notificationManager.dismissPendingFollow(it.pubkey) }
        for (action in actions) {
            if (action.follow) followUser(action.pubkey) else unfollowUser(action.pubkey)
            // Applied with no pill of its own (already done, or refused by the
            // safety check), and not queued again: nothing is pending now.
            if (pendingFollowActions.none { it.pubkey == action.pubkey }) {
                notificationManager.dismissPendingFollow(action.pubkey)
            }
        }
    }

    internal suspend fun FeedService.loadContactList() {
        val myGeneration = ++contactLoadGeneration
        // Whose list this load is for. Changed by the time there is an answer: nothing of it is kept.
        val owner = nostrService.activeHexPubkey
        _isLoadingContacts.value = true
        if (BuildConfig.DEBUG) Log.d(TAG, "loadContactList: starting, current followedPubkeys=${_followedPubkeys.value.size}")

        // Prime the local-edit guard from THIS account's durable backup so a relay
        // copy older than our last known edit can't clobber it — even on a cold
        // start where the feed snapshot expired. Reset across account switches so a
        // previous account's timestamp can't block the new account's relay copy.
        val accountKey = configStore.config.value.activeAccountNpub
            ?: configStore.config.value.ownerNpub
        if (ownContactListAccountKey != accountKey) {
            ownContactListAccountKey = accountKey
            ownContactListCreatedAt = 0L
        }
        // A copy is saved, and the guard set, as a list is signed: one refused since must not hold back the real list,
        // which is older.
        ownContactListCreatedAt = listOf(ownContactListCreatedAt, followingBackupService.latestContactListCreatedAt(accountKey))
            .maxOf { refusedLists.settledDate(owner, it) }

        fun stillOwner() = nostrService.activeHexPubkey == owner &&
            accountKey == configStore.config.value.let { it.activeAccountNpub ?: it.ownerNpub }

        // Asked right before [set] stores anything: the relay list lookup and the relays take a while. The new account's
        // own load may not have started yet (or not come, with a snapshot to show), so this one is over either way.
        suspend fun ifStillOwner(set: () -> Unit) = withContext(Dispatchers.Main.immediate) {
            if (myGeneration != contactLoadGeneration) return@withContext
            if (stillOwner()) set() else {
                Log.w(TAG, "loadContactList: account switched during the load, result dropped")
                _isLoadingContacts.value = false
            }
        }

        withContext(Dispatchers.IO) {
            try {
                val fetched = withTimeoutOrNull(CONTACT_LOAD_TIMEOUT_MS) {
                    fetchContactListFromRelays(owner)
                }?.let { countTaken(it) }
                val result = fetched?.best
                if (myGeneration != contactLoadGeneration) {
                    // Superseded by a newer call (e.g. an account switch) — this
                    // result may belong to a different account entirely, discard it.
                    if (BuildConfig.DEBUG) Log.d(TAG, "loadContactList: discarding stale result (generation $myGeneration superseded)")
                    return@withContext
                }
                if (result != null && result.createdAt >= ownContactListCreatedAt &&
                    result.createdAt != refusedContactListCreatedAt && !refusedLists.isRefused(result.asListCopy(owner))
                ) {
                    val (pubkeys, content, createdAt, tags) = result
                    if (BuildConfig.DEBUG) Log.d(TAG, "loadContactList: committing ${pubkeys.size} followed pubkeys (created_at=$createdAt)")
                    ifStillOwner {
                        contactListConfirmed = true
                        _followedPubkeys.value = pubkeys
                        contactListContent = content
                        contactListTags = tags
                        knownContactList = ContactManager.ListCopy(owner, tags, content, createdAt)
                        ownContactListCreatedAt = maxOf(ownContactListCreatedAt, createdAt)
                        lastContactListCreatedAt.updateAndGet { maxOf(it, createdAt) }
                        _hasAttemptedContactLoad.value = true
                        _isLoadingContacts.value = false
                        recomputeFilteredNotes()
                        // Re-issue the live primary REQ so a freshly-loaded (or
                        // refreshed-from-stale-snapshot) follow set streams new
                        // notes onto already-connected relays without a manual refresh.
                        resubscribePrimaryToConnected()

                        // Auto-snapshot for following backup
                        followingBackupService.maybeCreateSnapshot(
                            pubkeys = pubkeys,
                            pTags = pubkeys.map { listOf("p", it) },
                            contactListContent = content,
                            contactListCreatedAt = createdAt,
                            forAccountKey = accountKey,
                        )
                    }
                } else if (result != null) {
                    // The newest relay kind-3 is OLDER than the list we last
                    // published/committed locally — our latest edit (e.g. a fresh
                    // follow) hasn't propagated to these relays yet. Keep showing the
                    // local set, but never sign it here (Logen 2026-10-31: a list is
                    // signed only by a Save). The next follow tap fetches the newest
                    // copy again and edits that.
                    Log.w(TAG, "loadContactList: relay kind-3 stale (relay created_at=${result.createdAt} < local $ownContactListCreatedAt) — keeping ${_followedPubkeys.value.size} local follows, not re-publishing")
                    ifStillOwner {
                        contactListConfirmed = true
                        lastContactListCreatedAt.updateAndGet { maxOf(it, result.createdAt) }
                        // After a relaunch the local list's other tags are not in
                        // memory; the relay copy's are the newest known.
                        // Never one every relay refused, which the vault's own relay can still hold.
                        val copy = result.asListCopy(owner)
                            .let { refusedLists.settled(it) ?: it }
                        if (contactListTags.isEmpty()) contactListTags = copy.tags
                        val known = knownContactList
                        // Nor one a restore is still waiting on the relays for.
                        if (result.createdAt != refusedContactListCreatedAt &&
                            (known == null || known.owner != owner || known.createdAt < copy.createdAt)
                        ) {
                            knownContactList = copy
                        }
                        _hasAttemptedContactLoad.value = true
                        _isLoadingContacts.value = false
                        // A cached list from before the parse fix can hold you and
                        // your other accounts, added by the app, not by you.
                        _followedPubkeys.value = ContactManager.withoutAddedAccounts(
                            _followedPubkeys.value, result.pubkeys, deviceAccountHexes(),
                        )
                    }
                } else {
                    Log.w(TAG, "loadContactList: no contact list found (confirmed new account=${fetched?.confirmed == true})")
                    ifStillOwner {
                        // Only a genuinely new account (every relay answered,
                        // none had a list, or a key setup just made) may follow
                        // from empty; a timeout may not.
                        contactListConfirmed = fetched?.confirmed == true ||
                            FreshAccountKeys.isFresh(appContext, owner, 3)
                        _hasAttemptedContactLoad.value = true
                        _isLoadingContacts.value = false
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Contact list load failed: ${e.message}")
                ifStillOwner {
                    _hasAttemptedContactLoad.value = true
                    _isLoadingContacts.value = false
                }
            }
        }
        if (myGeneration == contactLoadGeneration) {
            withContext(Dispatchers.Main.immediate) { if (stillOwner()) applyPendingFollowActions() }
        }
    }

    /** One follow-list fetch: the newest list found, and whether the list is known (see ContactManager.loadConfirmsList). */
    private data class ContactFetch(
        val best: ContactListCopy?,
        val confirmed: Boolean,
        /** The refused lists found ([RefusedLists]) and the relay each came from; not in [best]. */
        val refused: List<Pair<String, ContactManager.ListCopy>> = emptyList(),
    )

    /** [fetch] with the refused lists one of the account's own relays has after all counted as real ([RefusedLists.taken]). */
    private suspend fun FeedService.countTaken(fetch: ContactFetch): ContactFetch {
        if (fetch.refused.isEmpty()) return fetch
        val own = nostrService.ownListRelays(fetch.refused.first().second.owner).map(ListMerge::key).toSet()
        val taken = fetch.refused.filter { (relay, _) -> ListMerge.key(relay) in own }.map { it.second }.onEach(refusedLists::taken)
        val newest = taken.maxByOrNull { it.createdAt }?.takeIf { it.createdAt > (fetch.best?.createdAt ?: 0L) } ?: return fetch
        return fetch.copy(best = ContactListCopy(contactManager.parseContactList(newest.tags).pubkeys, newest.content, newest.createdAt, newest.tags))
    }

    /** One relay copy of the list: its follows, content, created_at and every tag. */
    private data class ContactListCopy(val pubkeys: List<String>, val content: String, val createdAt: Long, val tags: List<List<String>>) {
        fun asListCopy(owner: String) = ContactManager.ListCopy(owner, tags, content, createdAt)
    }

    private suspend fun FeedService.fetchContactListFromRelays(owner: String): ContactFetch? {
        val config = configStore.config.value
        val relayUrls = buildList {
            config.nostrURL?.let { add(it) }
            config.inboxRelays?.let { addAll(it) }
            config.activeBlastrRelays.let { addAll(it) }
        }.distinct().take(5)

        if (BuildConfig.DEBUG) Log.d(TAG, "fetchContactList: trying ${relayUrls.size} relays: $relayUrls")
        if (BuildConfig.DEBUG) Log.d(TAG, "fetchContactList: owner=${owner.take(16)}...")

        if (relayUrls.isEmpty()) {
            Log.w(TAG, "fetchContactList: no relay URLs configured!")
            return null
        }

        return suspendCancellableCoroutine { cont ->
            var resumed = false
            val lock = ReentrantLock()
            // kind-3 is a REPLACEABLE event: the authoritative version is the one
            // with the newest created_at, NOT whichever relay answers first. Taking
            // first-to-arrive let a stale relay copy overwrite a fresh local edit —
            // e.g. unfollow someone, refresh, and they came back because an older
            // kind-3 won the race. Collect across relays and keep the newest.
            var best: ContactListCopy? = null
            val refused = mutableListOf<Pair<String, ContactManager.ListCopy>>()
            var graceJob: Job? = null
            val tally = ContactManager.EOSETally()

            fun resumeWithBest() {
                lock.withLock {
                    if (resumed) return
                    resumed = true
                    graceJob?.cancel()
                    val confirmed = contactManager.loadConfirmsList(best != null, relayUrls.size, tally.answeredCount())
                    cont.resume(ContactFetch(best, confirmed, refused.toList())) { _, _, _ -> }
                }
            }

            for (relayUrl in relayUrls) {
                scope.launch(Dispatchers.IO) {
                    val client = WebSocketClient(url = relayUrl, scope = scope, trustLocalhost = relayUrl.contains("localhost") || relayUrl.contains("127.0.0.1"), answersAuth = true)
                    val subId = "contacts-${UUID.randomUUID().toString().take(8)}"
                    tally.sent(subId, relayUrl)

                    // Tracked so it can be cancelled after disconnect — messages is a
                    // SharedFlow that never completes, so this would otherwise leak.
                    // Parsed on Default: a kind-3 can be hundreds of KB of JSON.
                    // Shared state below is behind `lock`.
                    val collector = scope.launch(processingDispatcher) {
                        client.messages.collect { msg ->
                            try {
                                val parsed = json.parseToJsonElement(msg).jsonArray
                                val type = parsed.getOrNull(0)?.jsonPrimitive?.contentOrNull
                                val msgSubId = parsed.getOrNull(1)?.jsonPrimitive?.contentOrNull
                                if (type == "EOSE" && msgSubId != null) {
                                    // Each relay counts once, and only for its own request.
                                    tally.eose(relayUrl, msgSubId)
                                    if (tally.answeredCount() >= relayUrls.size) resumeWithBest()
                                }
                                if (parsed.size >= 3 && type == "EVENT" && msgSubId != null && tally.isAnswer(relayUrl, msgSubId)) {
                                    val eventObj = parsed[2].jsonObject
                                    val kind = eventObj["kind"]?.jsonPrimitive?.intOrNull
                                    // A relay can send anything: only the user's own,
                                    // validly signed list counts.
                                    val author = eventObj["pubkey"]?.jsonPrimitive?.contentOrNull
                                    if (kind == 3 && author != null && author == owner &&
                                        HavenBridge.verifyEvent(eventObj.toString())) {
                                        val createdAt = eventObj["created_at"]?.jsonPrimitive?.longOrNull ?: 0L
                                        val tags = eventObj["tags"]?.jsonArray?.map { tagArr ->
                                            tagArr.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" }
                                        } ?: emptyList()
                                        val content = eventObj["content"]?.jsonPrimitive?.contentOrNull ?: ""

                                        val pubkeys = contactManager.parseContactList(tags).pubkeys
                                        if (BuildConfig.DEBUG) Log.d(TAG, "fetchContactList: kind:3 from $relayUrl tags=${tags.size} parsed=${pubkeys.size} created_at=$createdAt")
                                        // A list that follows nobody is still the real list; one every relay refused
                                        // never is, and counts as the list under it (RefusedLists).
                                        val sent = ContactManager.ListCopy(author, tags, content, createdAt)
                                        if (refusedLists.isRefused(sent)) lock.withLock { refused += relayUrl to sent }
                                        refusedLists.settled(sent)?.let { real ->
                                            lock.withLock {
                                                if (best == null || real.createdAt > best!!.createdAt) {
                                                    best = ContactListCopy(contactManager.parseContactList(real.tags).pubkeys, real.content, real.createdAt, real.tags)
                                                }
                                                // On the first result, start a short grace window so a
                                                // newer kind-3 from another relay can still win, then resume.
                                                if (graceJob == null && !resumed) {
                                                    graceJob = scope.launch {
                                                        delay(CONTACT_NEWEST_GRACE_MS)
                                                        resumeWithBest()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            } catch (_: Exception) {}
                        }
                    }

                    client.connect()
                    val filter = """{"kinds":[3],"authors":["$owner"],"limit":1}"""
                    if (BuildConfig.DEBUG) Log.d(TAG, "fetchContactList: asking $relayUrl")
                    val asking = client.sendWhenOpen(scope, listOf("[\"REQ\",\"$subId\",$filter]"))

                    delay(CONTACT_LOAD_TIMEOUT_MS)
                    asking.cancel()
                    collector.cancel()
                    client.disconnect()
                    // This relay is done. Resume with whatever is best so far (null if
                    // nothing was ever found) — the grace window already covers the
                    // common case; this backstops the all-timeout path.
                    resumeWithBest()
                }
            }
        }
    }

/**
 * A kind 3 that [ownerHex] wrote and signed. A relay can answer a REQ with
 * anything, and a restore from List backups (Scan Relays) republishes the list as yours.
 */
internal fun isOwnSignedContactList(event: JsonObject, ownerHex: String, verify: (String) -> Boolean): Boolean =
    (event["kind"] as? JsonPrimitive)?.intOrNull == 3 &&
        (event["pubkey"] as? JsonPrimitive)?.contentOrNull == ownerHex &&
        verify(event.toString())
