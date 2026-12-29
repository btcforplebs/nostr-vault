package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.FeedService.Companion.TAG
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * A follow made from the Fill your feed guide always counts (Logen's go
 * ee12548d, first-run report 2026-12-03). A new account must reach 5 with
 * no way out, so a follow that rolled back after a slow or refused publish
 * took the count down under the person's finger. Kept follows stay on the
 * list, the publish is retried quietly with backoff, and until a relay takes
 * it every other follow-list edit carries it along, so a later follow's
 * publish can't drop it.
 *
 * The one way out is the person saying no to the signer (cancel or decline):
 * then that follow, and only that one, is taken off again ([Taps]).
 */
internal object KeptFollow {
    /** About 8 minutes of tries; after that it stays on the screen's list and the next edit carries it. */
    const val MAX_ATTEMPTS = 12

    /** 2 s, doubling, at most a minute. */
    fun delayMs(attempt: Int): Long = (2_000L shl (attempt - 1).coerceIn(0, 5)).coerceAtMost(60_000L)

    /** [list] plus the kept follows of [owner] still waiting on a relay. */
    fun withPending(list: List<String>, pending: Map<String, String>, owner: String): List<String> {
        val add = pending.filter { (pk, account) -> account == owner && pk !in list }.keys.sorted()
        return if (add.isEmpty()) list else list + add
    }

    /** A relay took [published] for [owner]: its kept follows are done. */
    fun published(pending: MutableMap<String, String>, published: List<String>, owner: String) {
        for (pk in published) pending.remove(pk, owner)
    }

    /** Whether a failed publish is tried again: not once the person cancelled it or their signer declined. */
    fun retryAfter(why: FollowPublishFailure?): Boolean = why != FollowPublishFailure.SignerSaidNo

    /** One tap on Follow in the guide, with its retries. */
    class Tap(val pubkey: String) {
        @Volatile var cancelled = false
            internal set

        /** Follows of the same person made outside the guide while this one waited. */
        @Volatile var followedSince = 0
            internal set
    }

    /** The last guide tap on each person, per account, and whether it was cancelled. */
    class Taps {
        private val last = HashMap<Pair<String, String>, Tap>()
        internal val watchingSwitches = AtomicBoolean(false)

        /** A new tap: an earlier one on the same person, cancelled or still asking, no longer counts. */
        @Synchronized
        fun start(pubkey: String, owner: String, pending: MutableMap<String, String>): Tap {
            pending[pubkey] = owner
            return Tap(pubkey).also { last[owner to pubkey] = it }
        }

        @Synchronized
        fun isLast(tap: Tap, owner: String): Boolean = last[owner to tap.pubkey] === tap

        /**
         * The person said no to [tap]: no later edit carries it. Nothing when they followed again since, in the
         * guide or outside it ([followedSince]: what it was when they were asked).
         */
        @Synchronized
        fun cancel(tap: Tap, followedSince: Int, owner: String, pending: MutableMap<String, String>) {
            if (!isLast(tap, owner) || tap.followedSince != followedSince) return
            tap.cancelled = true
            pending.remove(tap.pubkey, owner)
        }

        /** The same no to a follow made outside the guide, of [people]; [waiting] is what [followedOutside] gave for it. */
        @Synchronized
        fun cancelOther(people: Collection<String>, waiting: List<Pair<Tap, Int>>, owner: String, pending: MutableMap<String, String>) {
            waiting.forEach { (tap, since) -> cancel(tap, since, owner, pending) }
            people.forEach { if (owner to it !in last) pending.remove(it, owner) }
        }

        /**
         * [people] are followed outside the guide: an earlier cancel there no longer counts. A guide tap still
         * waiting keeps its tries, or the next edit would carry it without the person knowing. Gives those.
         */
        @Synchronized
        fun followedOutside(people: Collection<String>, owner: String, pending: Map<String, String>): List<Pair<Tap, Int>> =
            people.mapNotNull { pk ->
                val tap = last[owner to pk] ?: return@mapNotNull null
                if (tap.cancelled || pending[pk] != owner) {
                    last.remove(owner to pk)
                    null
                } else {
                    tap to ++tap.followedSince
                }
            }

        /** On an account switch. A tap still waiting stays, as its follow does. */
        @Synchronized
        fun clearCancelled() {
            last.values.removeAll { it.cancelled }
        }

        /** Who [owner] cancelled and hasn't followed again. */
        @Synchronized
        fun cancelled(owner: String): Set<String> = last.filter { (key, tap) -> key.first == owner && tap.cancelled }.keys.mapTo(HashSet()) { it.second }
    }

    /** Worth another try: still waiting, for the account that is still active. */
    fun stillWanted(pubkey: String, pending: Map<String, String>, owner: String, activeNow: String): Boolean =
        pending[pubkey] == owner && owner == activeNow
}

/** A new guide tap. The first one starts forgetting the cancelled ones on each account switch. */
internal fun FeedService.startKeptFollow(pubkey: String, owner: String): KeptFollow.Tap {
    if (keptFollowTaps.watchingSwitches.compareAndSet(false, true)) {
        scope.launch { configStore.accountSwitches.collect { keptFollowTaps.clearCancelled() } }
    }
    return keptFollowTaps.start(pubkey, owner, keptFollowsPending)
}

/** Publishes a guide follow. Failed, it is tried again; the person said no, it is off the list and the pill says so. */
internal fun FeedService.publishKeptFollow(tap: KeptFollow.Tap, owner: String, shown: List<String>, attempt: Int) {
    publishContactList(shown, ContactManager.FollowEdit(add = listOf(tap.pubkey)), kept = tap) { why ->
        // A no to a prompt older than a follow made outside the guide since took nothing off ([Taps.cancel]).
        if (KeptFollow.retryAfter(why) || !tap.cancelled) retryKeptFollow(tap, owner, attempt + 1)
        else if (tap.pubkey in cancelledKeptFollows(owner) && nostrService.activeHexPubkey == owner) {
            notificationManager.followPublishFailed(listOf(tap.pubkey), profileDisplayName(tap.pubkey), followFailedMessage(follow = true, why))
        }
    }
}

/** Tries a kept follow's publish again after [KeptFollow.delayMs]; no pill for the wait. */
internal fun FeedService.retryKeptFollow(tap: KeptFollow.Tap, owner: String, attempt: Int) {
    if (attempt > KeptFollow.MAX_ATTEMPTS) {
        Log.w(TAG, "kept follow still unpublished after ${KeptFollow.MAX_ATTEMPTS} tries; the next edit carries it")
        return
    }
    scope.launch {
        delay(KeptFollow.delayMs(attempt))
        // Unfollowed and followed again since: that tap has its own tries.
        if (!keptFollowTaps.isLast(tap, owner)) return@launch
        if (!KeptFollow.stillWanted(tap.pubkey, keptFollowsPending, owner, nostrService.activeHexPubkey)) return@launch
        publishKeptFollow(tap, owner, KeptFollow.withPending(_followedPubkeys.value, keptFollowsPending, owner), attempt)
    }
}

/** The newest real list of [owner] known here. */
private fun FeedService.realFollows(owner: String): Set<String> =
    knownContactList?.takeIf { it.owner == owner }?.let { contactManager.parseContactList(it.tags).pubkeys.toSet() }.orEmpty()

/** The guide follows [owner] cancelled, without anyone on the real list since (followed in another app). */
internal fun FeedService.cancelledKeptFollows(owner: String): Set<String> =
    keptFollowTaps.cancelled(owner).let { if (it.isEmpty()) it else it - realFollows(owner) }

/** The list on screen without [tap]'s person, when it was cancelled; null leaves it alone. */
internal fun FeedService.withoutCancelledTap(tap: KeptFollow.Tap, owner: String): List<String>? {
    if (nostrService.activeHexPubkey != owner || tap.pubkey !in cancelledKeptFollows(owner)) return null
    return _followedPubkeys.value.takeIf { tap.pubkey in it }?.minus(tap.pubkey)
}

/**
 * What the screen goes back to after another edit failed ([lastRealFollows], [unsignedRollback]). A guide follow
 * cancelled while it was on its way is gone from the screen, but still in [shown] and [rollback], taken before: that
 * is no newer edit, and the rollback must not bring it back.
 */
internal fun FeedService.rollbackWithoutCancelled(refused: ContactManager.ListCopy?, shown: List<String>, rollback: List<String>?, owner: String): List<String>? {
    if (nostrService.activeHexPubkey != owner) return null
    val gone = cancelledKeptFollows(owner)
    val now = _followedPubkeys.value
    val untouched = gone.isNotEmpty() &&
        (now == shown - gone || refused != null && now == contactManager.parseContactList(refused.tags).pubkeys - gone)
    val asShown = if (untouched) now else shown
    val back = if (refused != null) lastRealFollows(refused, asShown, rollback) else unsignedRollback(asShown, rollback, owner)
    return back?.minus(gone)
}
