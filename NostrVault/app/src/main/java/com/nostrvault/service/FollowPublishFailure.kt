package com.nostrvault.service

/**
 * Why a follow or unfollow wasn't published ([publishContactList]), so the pill can say the real reason instead of a
 * bare "Couldn't follow, try again" (rd, 2026-11-27: 3 of 7 own relays dead, every tap refused with no reason).
 * Same cases and words as iOS FollowPublishFailure (Tory, nv-apple 2026-11-27 10:19Z).
 */
sealed interface FollowPublishFailure {
    /** The account has no relay list (kind 10002), checked on the relays just now ([OwnRelayListRefresh.None]). */
    data object NoRelayList : FollowPublishFailure

    /** Only [answered] of the account's [own] write relays answered: the newest list can't be checked. */
    data class OwnRelaysShort(val answered: Int, val own: Int) : FollowPublishFailure

    /**
     * The relay list names one relay: a follow edit needs two own relays to answer ([FollowListKnown]), so it can
     * never be checked until another is added (Logen 2026-11-27).
     */
    data object OneOwnRelay : FollowPublishFailure

    /** None of the account's own relays answered. */
    data object NoneAnswered : FollowPublishFailure

    /** One own relay answered: it takes two ([FollowListKnown]). */
    data object OneAnswered : FollowPublishFailure

    /** Every own relay answered, yet not enough to know the list (fewer than two relays in all, or "none" unproven). */
    data object NotEnoughAnswered : FollowPublishFailure

    /**
     * [relays] (hosts) are needed to check the newest list but are on Never connect, so they never answer (Relays
     * review 11-28: the refusal used to give no reason).
     */
    data class OnNeverConnect(val relays: List<String>) : FollowPublishFailure

    /** The signer returned nothing. */
    data object SignerDidNotSign : FollowPublishFailure

    /** The person cancelled the wait, or the signer declined ([NIP46SignError.personSaidNo]): not asked again by itself. */
    data object SignerSaidNo : FollowPublishFailure

    /** No relay took the signed list (a refusal, a timeout, or no connection from each). */
    data object AllRefused : FollowPublishFailure

    companion object {
        /**
         * The failure when the newest list isn't known: [OneOwnRelay] with a single own relay, [NoneAnswered] / [OneAnswered]
         * under two own relays answering, then [OwnRelaysShort] while
         * some of the [own] relays didn't answer (counted against all of them, dead ones too, as the text says),
         * [NotEnoughAnswered] once all of them did. [answeredBy] is every relay that answered, null when the lookup
         * itself failed (none did).
         */
        fun notKnown(
            own: Collection<String>,
            answeredBy: Collection<String>?,
            blocked: (String) -> Boolean = { com.nostrvault.relay.RelayBlocklist.isBlocked(it) },
        ): FollowPublishFailure {
            val mine = own.map(ListMerge::key).toSet()
            if (mine.isEmpty()) return NoRelayList
            // A relay the check needs is on Never connect: the reason when it alone keeps the list unknown (one own
            // relay, or every other counted relay answered).
            val off = FollowListKnown.neverConnect(own, blocked)
            if (off.isNotEmpty()) {
                val keys = answeredBy.orEmpty().map(ListMerge::key).toSet()
                val others = FollowListKnown.counted(own) - off.toSet()
                if (mine.size < 2 || others.all { it in keys }) return OnNeverConnect(off.map(::host))
            }
            if (mine.size < 2) return OneOwnRelay
            val answered = answeredBy.orEmpty().map(ListMerge::key).toSet().count { it in mine }
            // Same order as iOS (Tory, nv-apple 2026-11-27): under two answering first, then "only X of your Y".
            if (answered == 0) return NoneAnswered
            if (answered == 1) return OneAnswered
            return if (answered < mine.size) OwnRelaysShort(answered, mine.size) else NotEnoughAnswered
        }

        private fun host(key: String): String = key.substringAfter("://").trimEnd('/')
    }
}

/** The pill for a follow ([follow]) or unfollow that wasn't published because of [failure]. */
internal fun followFailedMessage(follow: Boolean, failure: FollowPublishFailure? = null): String =
    followFailedMessage(if (follow) "follow" else "unfollow", failure)

/** What Following Backup says when a restored list wasn't published. */
internal fun restoreFailedMessage(failure: FollowPublishFailure? = null): String =
    followFailedMessage("restore your follow list", failure)

private fun followFailedMessage(verb: String, failure: FollowPublishFailure?): String {
    return when (failure) {
        null -> "Couldn't $verb, try again"
        // Only after a fresh lookup found no list (OwnRelayListRefresh.None): same words as iOS #3451.
        FollowPublishFailure.NoRelayList ->
            "Couldn't $verb: your account has no relay list yet, so your follow list has nowhere to go. Nothing " +
                "changed. Add a relay in Settings › Relays, then try again."
        is FollowPublishFailure.OwnRelaysShort ->
            "Couldn't $verb: only ${failure.answered} of your ${failure.own} relays answered, so your newest follow " +
                "list can't be checked. Nothing changed. Remove dead relays in Settings › Relays, then try again."
        FollowPublishFailure.OneOwnRelay ->
            "Couldn't $verb: your relay list has only one relay, and your newest follow list needs two of your relays " +
                "to answer before it can be checked. Nothing changed. Add a relay in Settings › Relays, then try again."
        FollowPublishFailure.NoneAnswered ->
            "Couldn't $verb: none of your relays answered, so your newest follow list can't be checked. Nothing changed. " +
                "Check your connection, then try again."
        FollowPublishFailure.OneAnswered ->
            "Couldn't $verb: only 1 of your relays answered, and it takes 2 of them to check your newest follow list. " +
                "Nothing changed. Try again in a moment."
        FollowPublishFailure.NotEnoughAnswered ->
            "Couldn't $verb: not enough relays answered, so your newest follow list can't be checked. " +
                "Nothing changed. Try again in a moment."
        is FollowPublishFailure.OnNeverConnect -> {
            val one = failure.relays.size == 1
            "Couldn't $verb: ${failure.relays.joinToString(" and ")} ${if (one) "is" else "are"} on your Never Connect " +
                "list, and your newest follow list can't be checked without ${if (one) "it" else "them"}. Nothing " +
                "changed. Take ${if (one) "it" else "them"} off Never Connect, or add another relay, in Settings › " +
                "Relays, then try again."
        }
        FollowPublishFailure.SignerDidNotSign ->
            "Couldn't $verb: your signer didn't sign it. Nothing changed. Check your signer, then try again."
        FollowPublishFailure.SignerSaidNo ->
            "Couldn't $verb: you stopped waiting for your signer, or it declined. Nothing changed."
        FollowPublishFailure.AllRefused ->
            "Couldn't $verb: every relay refused it. Nothing changed. Check your relays in Settings › Relays."
    }
}
