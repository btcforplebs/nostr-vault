package com.nostrvault.service.emoji

import com.nostrvault.service.NostrEvent
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Emoji list (10030) changes run one after the other, each built on the list the one before saved (iOS #3118).
 * Two quick Adds used to start from the same old list side by side, so the second wiped out the first; run in turn,
 * the second could still read the relays' old copy (sent a moment ago, not there yet). [held] is the 10030 this
 * device last saved per account: the next change takes the newer of it and the list it was shown.
 */
class EmojiListChain {
    private val lock = Mutex()
    private val saved = ConcurrentHashMap<String, NostrEvent>()

    /** The 10030 this device last saved for [account], or null. */
    fun held(account: String): NostrEvent? = saved[account]

    /**
     * Runs [body] once every earlier change is done. [body] gets the list the change starts from (the newer of
     * [listed], the copy on screen, and [held]) and returns its result and the list it saved (null: nothing saved).
     */
    suspend fun <T> run(account: String, listed: NostrEvent?, body: suspend (shown: NostrEvent?) -> Pair<T, NostrEvent?>): T =
        lock.withLock {
            val (result, savedNow) = body(newer(listed?.takeIf { it.pubkey == account }, saved[account]))
            if (savedNow != null) saved[account] = savedNow
            result
        }

    companion object {
        /** The later of [a] and [b] by created_at ([a] on a tie). */
        fun newer(a: NostrEvent?, b: NostrEvent?): NostrEvent? = when {
            a == null -> b
            b == null -> a
            b.createdAt > a.createdAt -> b
            else -> a
        }
    }
}
