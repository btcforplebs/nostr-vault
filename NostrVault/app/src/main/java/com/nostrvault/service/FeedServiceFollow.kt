package com.nostrvault.service

import android.util.Log
import com.nostrvault.data.model.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import com.nostrvault.service.FeedService.Companion.TAG
import com.nostrvault.ui.notification.FollowKind

    /**
     * Signs [edit] onto the newest kind 3 (Logen 2026-10-31: never overwrite
     * a user's list). Right before signing it fetches the newest copy from
     * the relays and edits that, not the list read at launch: a follow made in
     * another app since is kept. When the relays don't answer, nothing is
     * signed (one "none" is not "you have none", see [ContactManager.saveBase]).
     *
     * [shown]: the list the screen shows for this edit. [rollback]: the list
     * before it. If the relays don't answer, signing fails, or every relay
     * refuses the event, and nothing has changed the list since, [rollback]
     * (or, refused, the last list that wasn't: [lastRealFollows])
     * is put back so the screen never shows a follow that was not published;
     * then [onFailed] runs, on the main thread.
     *
     * [kept]: the tap of a guide follow ([KeptFollow]), which has no [rollback]: only the person saying no to the
     * signer takes it off again.
     */
    internal fun FeedService.publishContactList(
        shown: List<String>,
        edit: ContactManager.FollowEdit,
        rollback: List<String>? = null,
        kept: KeptFollow.Tap? = null,
        onFailed: ((why: FollowPublishFailure?) -> Unit)? = null,
    ) {
        // Discovery's follows-of-follows tally is an hour-long cache of the
        // old list: after an unfollow it kept everyone that follow brought
        // in. The next Discovery visit counts again. (The relay's web reloads
        // itself: it rebuilds on a new list and the FileObserver re-reads it.)
        lastExtendedNetworkLoadTime = 0L
        val owner = nostrService.activeHexPubkey
        val waiting = if (kept == null) keptFollowTaps.followedOutside(edit.add, owner, keptFollowsPending) else emptyList()
        val keptSince = kept?.followedSince ?: 0
        // A key set up on this device has no list anywhere yet.
        val freshKey = FreshAccountKeys.isFresh(appContext, owner, 3)
        // Signed as the account this list belongs to: a switch while a signer
        // prompt is open must not put A's follows under B's key.
        val lock = nostrService.lockPostingAccount()
        var refusal: FollowPublishFailure? = null
        // Both on the main thread: whether every relay refused it, and the tags and content it took the place of.
        var refusedEverywhere = false
        var replaced: Pair<List<List<String>>, String>? = null
        val fail: (refused: ContactManager.ListCopy?) -> Unit = { refused ->
            scope.launch(Dispatchers.Main.immediate) {
                refusedEverywhere = refused != null
                replaced?.takeIf { nostrService.activeHexPubkey == owner }?.let { (tags, content) ->
                    val real = refusedLists.settled(refused)
                    contactListTags = real?.tags ?: tags
                    contactListContent = real?.content ?: content
                    replaced = null
                }
                val restore = if (kept != null) withoutCancelledTap(kept, owner) else rollbackWithoutCancelled(refused, shown, rollback, owner)
                if (restore != null) {
                    _followedPubkeys.value = restore
                    recomputeFilteredNotes()
                    // A failed follow's REQ still holds everyone in [restore] (the tap only added its author), and
                    // sending it again reloaded the feed a second time for every failed tap (user report, 3.5.4
                    // (185), 2027-01-02). Re-sent only when a relay's last REQ was built without someone [restore]
                    // brings back: a relay that reconnected after an unfollow, or a later tap's re-send (Tod, #4557).
                    if (FollowRollbackResend.needed(restore, scrollBack.sentFollows, connectedFeedRelays())) {
                        resubscribePrimaryToConnected()
                    }
                }
                onFailed?.invoke(refusal)
            }
        }
        // Bump the local-edit guard synchronously to "now" so an immediate contact
        // refresh (firing before the async sign/post below completes) can't accept a
        // stale relay copy and drop the edit we're about to publish.
        val config = configStore.config.value
        val accountKey = config.activeAccountNpub ?: config.ownerNpub
        ownContactListAccountKey = accountKey
        ownContactListCreatedAt = maxOf(ownContactListCreatedAt, System.currentTimeMillis() / 1000L)
        val alsoAsk = (config.inboxRelays.orEmpty() + config.readRelays.take(3)).distinct()
        contactEditsInFlight.incrementAndGet()
        scope.launch(Dispatchers.IO) {
            var last = false
            // One at a time, each in a later second than the newest list
            // signed or loaded: two in one second tie, and relays keep the
            // lower id, dropping the other's follows.
            val saved = try {
                contactListPublishMutex.withLock {
                    // A guide try that waited behind the same follow made outside the guide, and that one was
                    // cancelled: not asked again, and the pill has been shown.
                    if (kept?.cancelled == true) return@withLock null
                    // Only the account's own relays (its kind 10002) say the list is known, never the app's
                    // defaults (Logen 2026-11-01), so they are asked too.
                    // None known here: the relay list is looked up again, and only a list confirmed missing is
                    // "no relay list"; no answer is "none of your relays answered" (OwnRelayListRefresh, iOS #3451).
                    val (own, refreshed) = if (freshKey) emptyList<String>() to null else runCatching { nostrService.ownRelaysForFollow(owner) }
                        .onFailure { if (it is CancellationException) throw it }
                        .getOrDefault(emptyList<String>() to OwnRelayListRefresh.Unknown)
                    if (refreshed == OwnRelayListRefresh.Unknown) {
                        refusal = FollowPublishFailure.NoneAnswered
                        Log.w(TAG, "contact list not signed: own relay list not answered")
                        return@withLock null
                    }
                    val asked = runCatching { nostrService.lookupNewestReplaceable(3, owner, (FollowListKnown.askAlso(own) + alsoAsk).distinct()) }
                        .onFailure { if (it is CancellationException) throw it }
                        .getOrNull()
                    // A relay can still hold a list the others refused: the newest real one counts, or the one under it.
                    // One of the account's own relays has it after all: not refused.
                    if (asked != null) refusedLists.taken(asked, own)
                    val lookup = asked?.let(refusedLists::real)
                    // And the one this app still has, when only that is left of it (ListBackupService.currentList says to come here).
                    val fetched = listOfNotNull(lookup?.event?.asListCopy(), refusedLists.settled(asked?.event?.asListCopy()), refusedLists.lastReal(owner).takeIf { lookup != null })
                        .maxByOrNull { it.createdAt }
                    // Own relays that never connected drop out of the count (FollowListKnown, Logen 2026-11-27).
                    val why = if (lookup == null) ListMerge.NOT_ANSWERED
                        else FollowListKnown.unknownWhy(own, lookup, fetched != null || knownContactList?.owner == owner)
                    // "No list" while the screen shows follows (restored at launch, no copy held yet) is unproven, however
                    // many relays answered: building on nothing would publish just this edit and wipe the list. Same as
                    // web guardRefusal's appCount (Tron, #2612). A fresh key has none.
                    // Nor when one found was refused and the list under it isn't kept any more (RefusedLists.lost).
                    val noneUnproven = fetched == null && knownContactList?.owner != owner && !freshKey &&
                        ((shown.toSet() - edit.add.toSet() - edit.remove.toSet()).isNotEmpty() || asked?.event?.asListCopy()?.let(refusedLists::lost) == true)
                    val confirmedNone = lookup != null && !noneUnproven && FollowListKnown.confirmsNone(own, lookup, held = knownContactList?.owner == owner)
                    val base = ContactManager.saveBase(owner, fetched, confirmedNone, freshKey, knownContactList, why)
                    if (base == null) {
                        refusal = when {
                            why == ListMerge.NO_RELAY_LIST -> FollowPublishFailure.NoRelayList
                            why == null && noneUnproven -> FollowPublishFailure.NotEnoughAnswered
                            else -> FollowPublishFailure.notKnown(own, lookup?.answeredBy)
                        }
                        Log.w(TAG, "contact list not signed: ${why ?: "relays didn't answer"} (${lookup?.answered ?: 0}/${lookup?.asked ?: 0}, ${own.size} own)")
                        return@withLock null
                    }
                    knownContactList = base
                    lastContactListCreatedAt.updateAndGet { maxOf(it, base.createdAt) }
                    val basePubkeys = contactManager.parseContactList(base.tags).pubkeys
                    // A guide follow still retrying rides along, so another edit can't publish it away.
                    val pubkeys = KeptFollow.withPending(edit.applyTo(basePubkeys), keptFollowsPending, owner)
                    // Already so on the newest copy (done in another app): nothing to sign.
                    if (pubkeys == basePubkeys) return@withLock base
                    val tags = ContactManager.contactListTags(pubkeys, base.tags)
                    // Signed later than the base, even when it is dated a little ahead (MAX_SKEW): signed older, relays
                    // keep that copy and this edit is lost. From the base, which saveBase keeps within MAX_SKEW, never
                    // from lastContactListCreatedAt: that counter is service-wide, only grows, and a load can set it to
                    // a copy dated a day ahead, which would date every later follow a day ahead (Tron, #1469).
                    var saidNo = false
                    val event = runCatching { nostrService.signEventAsync(
                        kind = 3,
                        content = base.content,
                        tags = tags,
                        lockedTo = lock,
                        notBefore = refusedLists.notBefore(owner, base.createdAt),
                    ) }.onFailure { Log.e(TAG, "contact list not signed: ${it.message}") }
                        .getOrElse { e ->
                            // The list is the previous account's: nothing to roll back here.
                            if (e is PostingAccount.AccountChangedException) return@launch
                            saidNo = NIP46SignError.personSaidNo(e)
                            null
                        } ?: run {
                            refusal = if (saidNo) FollowPublishFailure.SignerSaidNo else FollowPublishFailure.SignerDidNotSign
                            // Before the lock is let go, so the edit waiting for it can't carry this one along.
                            if (saidNo) {
                                if (kept != null) keptFollowTaps.cancel(kept, keptSince, owner, keptFollowsPending)
                                else keptFollowTaps.cancelOther(edit.add, waiting, owner, keptFollowsPending)
                            }
                            return@withLock null
                        }
                    lastContactListCreatedAt.updateAndGet { maxOf(it, event.createdAt) }
                    ContactManager.ListCopy(owner, tags, base.content, event.createdAt).also {
                        knownContactList = it
                        // Record the published list's created_at + a durable backup so a
                        // later relay fetch returning an older copy can't clobber this edit.
                        ownContactListCreatedAt = maxOf(ownContactListCreatedAt, event.createdAt)
                        followingBackupService.maybeCreateSnapshot(
                            pubkeys = pubkeys,
                            pTags = tags,
                            contactListContent = base.content,
                            contactListCreatedAt = event.createdAt,
                            forAccountKey = accountKey,
                        )
                        nostrService.postEvent(event) { outcome ->
                            // The key has a list once a relay holds it; from then on its load must find it.
                            // Not at sign: refused everywhere and the app restarted, a still-fresh key
                            // would need every relay to answer "none" first (Tron, 3.3.1 ship check §2).
                            if (outcome == BroadcastTally.Outcome.ACCEPTED) {
                                FreshAccountKeys.clear(appContext, owner, 3)
                                KeptFollow.published(keptFollowsPending, pubkeys, owner)
                            } else {
                                refusal = FollowPublishFailure.AllRefused
                                // The next edit builds on the list before it, not on one nobody has.
                                listRefused(it, base)
                                fail(it)
                            }
                        }
                    }
                }
            } finally {
                last = contactEditsInFlight.decrementAndGet() == 0
            }
            if (saved == null) {
                fail(null)
                return@launch
            }
            // The list as saved: the newest copy with this edit. Shown once no other edit is still on its way.
            val pubkeys = contactManager.parseContactList(saved.tags).pubkeys
            withContext(Dispatchers.Main.immediate) {
                // Refused already: what it replaced is back on the screen.
                if (refusedEverywhere) return@withContext
                replaced = contactListTags to contactListContent
                contactListTags = saved.tags
                contactListContent = saved.content
                if (last && _followedPubkeys.value != pubkeys && nostrService.activeHexPubkey == owner) {
                    _followedPubkeys.value = pubkeys
                    recomputeFilteredNotes()
                    resubscribePrimaryToConnected()
                }
            }
        }
    }

    /** Best display name for a pubkey (profile name or truncated hex). */
    internal fun FeedService.profileDisplayName(pubkey: String): String =
        nostrService.profiles.value[pubkey]?.bestName ?: "${pubkey.take(8)}..."

    /**
     * The list to put back after a refused publish: [rollback], unless there
     * is none or the list changed since ([current] is no longer what was
     * [published]), when a newer edit owns it. Null leaves it alone.
     */
    internal fun followRollback(current: List<String>, published: List<String>, rollback: List<String>?): List<String>? =
        rollback?.takeIf { current == published }

    /**
     * A read-only account (no key here, no outside signer) can't sign a follow
     * list, and "try again" never helps: say so and stop before signing.
     */
    internal fun FeedService.refuseIfReadOnly(pubkey: String, follow: Boolean): Boolean {
        if (!nostrService.isReadOnlyAccount()) return false
        notificationManager.showFollow(profileDisplayName(pubkey), FollowKind.FAILED(readOnlyFollowMessage(follow)), pubkey = pubkey)
        return true
    }

    internal fun readOnlyFollowMessage(follow: Boolean): String =
        "This account is read-only. Add its key to ${if (follow) "follow" else "unfollow"}."

    /** [undo], when given, is offered on the "Followed" pill. */
    internal fun FeedService.followUserImpl(pubkey: String, undo: (() -> Unit)? = null, keep: Boolean = false): Result<Unit> {
        if (refuseIfReadOnly(pubkey, follow = true)) return Result.failure(FollowActionError.ReadOnly)
        if (!_hasAttemptedContactLoad.value || _isLoadingContacts.value) {
            queueFollowAction(pubkey, follow = true)
            return Result.failure(FollowActionError.ContactsNotLoaded)
        }
        val displayName = profileDisplayName(pubkey)
        val currentPTags = _followedPubkeys.value.map { listOf("p", it) }
        val result = contactManager.prepareFollow(
            pubkey = pubkey,
            currentPTags = currentPTags,
            currentPubkeys = _followedPubkeys.value,
            hasAttemptedLoad = _hasAttemptedContactLoad.value,
            isLoading = _isLoadingContacts.value,
            listConfirmed = contactListConfirmed,
        )
        return result.fold(
            onSuccess = { followResult ->
                val previous = _followedPubkeys.value
                _followedPubkeys.value = followResult.pubkeys
                if (keep) {
                    // A follow from the guide counts until the person says no to the signer: retried quietly (KeptFollow).
                    val owner = nostrService.activeHexPubkey
                    publishKeptFollow(startKeptFollow(pubkey, owner), owner, followResult.pubkeys, attempt = 0)
                } else publishContactList(followResult.pubkeys, ContactManager.FollowEdit(add = listOf(pubkey)), rollback = previous) { why ->
                    notificationManager.followPublishFailed(listOf(pubkey), displayName, followFailedMessage(follow = true, why))
                }
                // Re-filter so already-loaded notes from the newly-followed author
                // surface immediately in the Following feed.
                recomputeFilteredNotes()
                // Re-issue the live primary REQ so the new follow's FUTURE notes
                // stream in without waiting for a full refresh.
                resubscribePrimaryToConnected()
                notificationManager.showFollow(displayName, FollowKind.FOLLOWED, undo, pubkey = pubkey)
                Result.success(Unit)
            },
            onFailure = {
                if (it is ContactManager.FollowActionError.ListUnavailable) {
                    // Kept queued and retried; never published against an unknown list.
                    queueFollowAction(pubkey, follow = true)
                    return Result.failure(it)
                }
                // A tap made while the list read empty: it was already done (iOS
                // resolves .alreadyFollowing as followed).
                val kind = if (it is ContactManager.FollowActionError.AlreadyFollowing) FollowKind.FOLLOWED
                else FollowKind.FAILED(it.message ?: "Failed")
                notificationManager.showFollow(displayName, kind, pubkey = pubkey)
                Result.failure(it)
            },
        )
    }

    /** [undo], when given, is offered on the "Unfollowed" pill. */
    internal fun FeedService.unfollowUserImpl(pubkey: String, undo: (() -> Unit)? = null): Result<Unit> {
        if (refuseIfReadOnly(pubkey, follow = false)) return Result.failure(FollowActionError.ReadOnly)
        keptFollowsPending.remove(pubkey)
        if (!_hasAttemptedContactLoad.value || _isLoadingContacts.value) {
            queueFollowAction(pubkey, follow = false)
            return Result.failure(FollowActionError.ContactsNotLoaded)
        }
        val displayName = profileDisplayName(pubkey)
        val currentPTags = _followedPubkeys.value.map { listOf("p", it) }
        val result = contactManager.prepareUnfollow(
            pubkey = pubkey,
            activeAccountHex = nostrService.activeHexPubkey,
            currentPTags = currentPTags,
            currentPubkeys = _followedPubkeys.value,
            hasAttemptedLoad = _hasAttemptedContactLoad.value,
            isLoading = _isLoadingContacts.value,
            listConfirmed = contactListConfirmed,
        )
        return result.fold(
            // One deliberate unfollow from a list that loaded is always allowed,
            // even to 0: prepareUnfollow already refuses a list that didn't load.
            onSuccess = { followResult ->
                val previous = _followedPubkeys.value
                _followedPubkeys.value = followResult.pubkeys
                publishContactList(followResult.pubkeys, ContactManager.FollowEdit(remove = listOf(pubkey)), rollback = previous) { why ->
                    notificationManager.followPublishFailed(listOf(pubkey), displayName, followFailedMessage(follow = false, why))
                }
                // Re-filter so the unfollowed author's notes disappear from the
                // Following feed immediately (the filter excludes non-follows).
                recomputeFilteredNotes()
                // The live REQ is left as it is: the filter hides their new notes, and a rollback then finds them
                // still in it, with no second REQ (user report, 3.5.4 (185)). It drops them the next time the
                // follow set is sent for another reason; a rollback after such a send re-sends (FollowRollbackResend).
                notificationManager.showFollow(displayName, FollowKind.UNFOLLOWED, undo, pubkey = pubkey)
                Result.success(Unit)
            },
            onFailure = {
                if (it is ContactManager.FollowActionError.ListUnavailable) {
                    // Kept queued and retried; never published against an unknown list.
                    queueFollowAction(pubkey, follow = false)
                    return Result.failure(it)
                }
                notificationManager.showFollow(displayName, FollowKind.FAILED(it.message ?: "Failed"), pubkey = pubkey)
                Result.failure(it)
            },
        )
    }

    /**
     * Block for the active account. This wrote the legacy flat `blockedNpubs`,
     * which the feed filter ignores once a per-account list exists, and then
     * published that stale list as the owner's mute list, dropping anyone
     * blocked from Settings and, on a second account, signing as the owner.
     */
    internal fun FeedService.blockUserImpl(hexPubkey: String) {
        val npub = nostrService.hexToNpub(hexPubkey) ?: return
        if (npub in configStore.config.value.blockedForActiveAccount()) return
        configStore.blockProfile(npub)
        publishActiveMuteList(add = listOf(npub))
        _notes.value = _notes.value.filter { it.pubkey != hexPubkey }
        recomputeFilteredNotes()
    }

    internal fun FeedService.unblockUserImpl(hexPubkey: String) {
        val npub = nostrService.hexToNpub(hexPubkey) ?: return
        if (npub !in configStore.config.value.blockedForActiveAccount()) return
        val privateBefore = configStore.config.value.let { it.privateBlockedNpubsPerAccount[it.activeOrOwnerNpub()].orEmpty() }
        configStore.unblockProfile(npub)
        publishActiveMuteList(remove = listOf(npub), privateBefore = privateBefore)
    }

    /** The feed relays connected now: the ones [resubscribePrimaryToConnected] sends to. */
    internal fun FeedService.connectedFeedRelays(): List<String> =
        feedClients.filterValues { it.connectionState.value == com.nostrvault.data.remote.WebSocketClient.ConnectionState.CONNECTED }.keys.toList()
