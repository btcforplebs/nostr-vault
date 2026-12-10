package com.nostrvault.service

/**
 * What a fresh lookup of the account's own relay list (kind 10002) says, for a follow made while no own write relays
 * are known here (`NostrService.outboxRelays` empty). The app used to refuse such a tap with "no relay list" as soon
 * as no relay answered, even for an account whose 10002 names four write relays (Logen 2026-12-10, beaaaac2).
 * Same cases as iOS OwnRelayListRefresh (#3451).
 */
sealed interface OwnRelayListRefresh {
    /** A signed list with usable write relays: take them and check the follow list. */
    data class Found(val write: List<String>) : OwnRelayListRefresh

    /** Every relay asked answered and none has a list, or the newest list names no usable write relays. */
    data object None : OwnRelayListRefresh

    /** Not every relay answered: a list may exist. Look again later. */
    data object Unknown : OwnRelayListRefresh

    companion object {
        /** Waits before the second and third lookup when the first ones weren't answered. */
        val RETRY_DELAYS_MS = listOf(2_000L, 5_000L)

        /**
         * [write]: the write relays of the newest list found, null when none was found. [confirmedNone]: every relay
         * asked answered with no list ([NostrService.ReplaceableLookup.confirmedNone]). Loopback addresses don't count
         * as own relays ([ownRelaysOf]).
         */
        fun outcome(write: List<String>?, confirmedNone: Boolean): OwnRelayListRefresh {
            if (write != null) {
                val usable = ownRelaysOf(write)
                return if (usable.isEmpty()) None else Found(usable)
            }
            return if (confirmedNone) None else Unknown
        }

        /**
         * Whether a relay-list fetch for a pubkey still has something to fill. One of the device's own accounts also
         * needs its write relays: with only the read and DM lists held, the fetch was skipped for good and every
         * follow had to look the list up again (Logen 2026-12-10).
         */
        fun needsFetch(hasInbox: Boolean, hasDM: Boolean, hasOutbox: Boolean, ownAccount: () -> Boolean): Boolean =
            !hasInbox || !hasDM || (!hasOutbox && ownAccount())
    }
}
