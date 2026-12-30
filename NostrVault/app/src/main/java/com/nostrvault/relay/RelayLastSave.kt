package com.nostrvault.relay

/**
 * Each account's last Save of its relay list and DM inbox, one record for
 * every screen that saves them: a Save still at the signer, or not on the
 * relays yet, is known to the next screen too. Without it that screen could
 * start from the copy before the Save, and saving there would undo it. In
 * memory only. Accounts are hex pubkeys. iOS `RelayLastSave`.
 */
class RelayLastSave(private val now: () -> Long = { System.currentTimeMillis() / 1000 }) {
    enum class ListKind { RELAYS, DMS }

    private data class Step(val waitingSince: Long? = null, val signedAt: Long? = null)

    private val steps = HashMap<Pair<String, ListKind>, Step>()

    /** Handed to the signer, no answer yet. */
    @Synchronized fun began(account: String, list: ListKind) {
        steps[account to list] = (steps[account to list] ?: Step()).copy(waitingSince = now())
    }

    /** The signer signed it and it is being sent: [createdAt] is the list every later lookup must find, or a newer one. */
    @Synchronized fun signed(account: String, list: ListKind, createdAt: Long) {
        val was = steps[account to list] ?: Step()
        steps[account to list] = was.copy(signedAt = maxOf(createdAt, was.signedAt ?: 0))
    }

    /** The Save is over, whether it went out or not. */
    @Synchronized fun settled(account: String, list: ListKind) {
        steps[account to list]?.let { steps[account to list] = it.copy(waitingSince = null) }
    }

    /** created_at of the last list signed here, or null: a copy older than it is out of date, however late it turns up. */
    @Synchronized fun signedAt(account: String, list: ListKind): Long? = steps[account to list]?.signedAt

    /** An answer that never came stops counting after [GIVE_UP_S], so it can't block Save for good. */
    @Synchronized fun isWaiting(account: String, list: ListKind): Boolean =
        steps[account to list]?.waitingSince?.let { now() - it < GIVE_UP_S } == true

    /** [published] was looked up before the relays had the account's last Save. */
    @Synchronized fun isBehind(account: String, published: RelayDraft.Published): Boolean =
        behind(account, ListKind.RELAYS, published.relayListAt) || behind(account, ListKind.DMS, published.dmListAt)

    private fun behind(account: String, list: ListKind, foundAt: Long?): Boolean =
        !RelayDraft.hasLastSave(foundAt, signedAt(account, list))

    companion object {
        const val GIVE_UP_S = 300L
        /** How often, and how far apart, a lookup asks again while the relays lag. */
        const val LOOK_AGAIN = 3
        const val LOOK_AGAIN_AFTER_MS = 2_000L

        val shared = RelayLastSave()

        /** Not known, so nothing is saved from it: the page says it couldn't be checked, and offers Check again. */
        fun unsettled(published: RelayDraft.Published): RelayDraft.Published = published.copy(
            relayListKnown = false, relayListNoneFound = false, dmListKnown = false, dmListNoneFound = false,
        )
    }
}
