package com.nostrvault.service

import android.util.Log
import com.nostrvault.service.FeedService.Companion.TAG
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * A follow made from the Fill your feed guide always counts (Logen's go
 * ee12548d, first-run report 2026-12-03). A new account must reach 5 with
 * no way out, so a follow that rolled back after a slow or refused publish
 * took the count down under the person's finger. Kept follows stay on the
 * list, the publish is retried quietly with backoff, and until a relay takes
 * it every other follow-list edit carries it along, so a later follow's
 * publish can't drop it.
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

    /** Worth another try: still waiting, for the account that is still active. */
    fun stillWanted(pubkey: String, pending: Map<String, String>, owner: String, activeNow: String): Boolean =
        pending[pubkey] == owner && owner == activeNow
}

/** Tries a kept follow's publish again after [KeptFollow.delayMs]; no pill either way. */
internal fun FeedService.retryKeptFollow(pubkey: String, owner: String, attempt: Int) {
    if (attempt > KeptFollow.MAX_ATTEMPTS) {
        Log.w(TAG, "kept follow still unpublished after ${KeptFollow.MAX_ATTEMPTS} tries; the next edit carries it")
        return
    }
    scope.launch {
        delay(KeptFollow.delayMs(attempt))
        if (!KeptFollow.stillWanted(pubkey, keptFollowsPending, owner, nostrService.activeHexPubkey)) return@launch
        val shown = KeptFollow.withPending(_followedPubkeys.value, keptFollowsPending, owner)
        publishContactList(shown, ContactManager.FollowEdit(add = listOf(pubkey))) { why ->
            if (KeptFollow.retryAfter(why)) retryKeptFollow(pubkey, owner, attempt + 1)
        }
    }
}
