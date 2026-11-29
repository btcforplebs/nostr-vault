package com.nostrvault.relay

import com.nostrvault.relay.RelayMatrix.Job

/**
 * The simple Relays screen's edits on a [RelayDraft.State] (outbox plan §2).
 * One switch per relay under "Your relays" is My posts + Mentions together;
 * the Messages switch is the DM inbox. Pure, so the rules are tested.
 */
object RelaysSimple {

    /** The jobs the "Your relays" switch turns on and off together. */
    val PUBLIC_JOBS = setOf(Job.WRITE, Job.READ)

    /** Rows the simple screen shows: Yours, not removed. */
    fun rows(state: RelayDraft.State): List<RelayDraft.Row> =
        RelayDraft.rows(state).filter { !it.removed && it.entry.section == RelayDraft.Section.YOURS }

    /**
     * The lists as published: only the rows in Yours. The simple screen warns
     * from these, so an account whose relays are still device-only (nothing
     * published yet) is told it has no relay for posts, mentions or messages.
     */
    fun publishedLists(state: RelayDraft.State): RelayMatrix.Lists {
        val yours = state.yours
        fun mine(list: List<String>) = list.filter { RelayMatrix.key(it) in yours }
        return state.draft.copy(read = mine(state.draft.read), write = mine(state.draft.write), dms = mine(state.draft.dms))
    }

    /** The "Your relays" switch is on when the relay has both My posts and Mentions. */
    fun isPublicOn(row: RelayDraft.Row): Boolean = PUBLIC_JOBS.all(row::has)

    fun settingPublic(state: RelayDraft.State, key: String, on: Boolean): RelayDraft.State =
        PUBLIC_JOBS.fold(state) { acc, job -> RelayDraft.set(acc, key, job, on) }

    /**
     * "Use recommended relays": every relay in Yours is turned off for My
     * posts, Mentions and Messages (kept as a row, not deleted), and the
     * recommended relays are on for all three.
     */
    fun usingRecommended(state: RelayDraft.State): RelayDraft.State {
        val off = rows(state).fold(state) { acc, row ->
            listOf(Job.WRITE, Job.READ, Job.DMS).fold(acc) { s, job -> RelayDraft.set(s, row.entry.key, job, false) }
        }
        return RelayMatrix.recommendedRelays.fold(off) { acc, url -> RelayDraft.add(acc, url, setOf(Job.WRITE, Job.READ, Job.DMS)) }
    }

    /** What "Add a relay" does with what was typed. */
    sealed class Added {
        /** Not a relay address. */
        data object Invalid : Added()
        /** Not a public address: it can only go under Advanced → This device only. */
        data object NotPublic : Added()
        data class Ok(val url: String) : Added()
    }

    fun parse(typed: String): Added {
        val url = RelayMatrix.relayURL(typed) ?: return Added.Invalid
        return if (RelayDraft.listable(url)) Added.Ok(url) else Added.NotPublic
    }
}
