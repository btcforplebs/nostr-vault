package com.nostrvault.relay

/**
 * Each account's last Save of its relay list and DM inbox, one record for
 * every screen that saves them: a Save still at the signer, or not on the
 * relays yet, is known to the next screen too. Without it that screen could
 * start from the copy before the Save, and saving there would undo it. In
 * memory only. iOS `RelayLastSave`.
 */
class RelayLastSave(private val now: () -> Long = { System.currentTimeMillis() / 1000 }) {
    enum class ListKind { RELAYS, DMS }

    private data class Step(val waitingSince: Long? = null, val signedAt: Long? = null, val signedSeen: Long = 0)

    private val steps = HashMap<Pair<String, ListKind>, Step>()

    /** Handed to the signer, no answer yet. */
    @Synchronized fun began(account: String, list: ListKind) {
        steps[account to list] = (steps[account to list] ?: Step()).copy(waitingSince = now())
    }

    /** The signer's answer: the published list's created_at, or null when it didn't go out. */
    @Synchronized fun settled(account: String, list: ListKind, signedAt: Long?) {
        val was = steps[account to list] ?: Step()
        steps[account to list] = if (signedAt == null) was.copy(waitingSince = null) else Step(null, signedAt, now())
    }

    /** An answer that never came stops counting after [GIVE_UP_S], so it can't block Save for good. */
    @Synchronized fun isWaiting(account: String, list: ListKind): Boolean =
        steps[account to list]?.waitingSince?.let { now() - it < GIVE_UP_S } == true

    /** [published] was looked up before the relays had the account's last Save. */
    @Synchronized fun isBehind(account: String, published: RelayDraft.Published): Boolean =
        behind(account, ListKind.RELAYS, published.relayListAt) || behind(account, ListKind.DMS, published.dmListAt)

    private fun behind(account: String, list: ListKind, foundAt: Long?): Boolean {
        val step = steps[account to list] ?: return false
        val signedAt = step.signedAt ?: return false
        return (foundAt ?: 0) < signedAt && now() - step.signedSeen < REACH_S
    }

    companion object {
        const val GIVE_UP_S = 300L
        /** Relays that still don't have it after this never took it: the published copy is what counts again. */
        const val REACH_S = 60L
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
