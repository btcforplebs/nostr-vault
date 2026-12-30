package com.nostrvault.ui.screens.relayriver

import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.ui.screens.settings.RelaysPageModel

/**
 * Adding and removing a relay from the river: the rules and the words. It only
 * changes a My Relays draft ([RelayDraft.State]); My Relays' own Save writes
 * and publishes it ([RiverRelaySave]). Pure. iOS `RiverRelayEdit`.
 */
internal object RiverRelayEdit {
    /** The lists a relay here can be on, in the order they are read out. */
    val JOBS = listOf(Job.READ, Job.WRITE, Job.DMS)

    object Words {
        const val ADD_TITLE = "Add a relay"
        const val PLACEHOLDER = "relay.example.com"
        const val ADD_FOOTER = "Add publishes your lists, so other Nostr apps see it too."
        const val NOT_AN_ADDRESS = "That isn't a relay address. It looks like relay.example.com."
        const val OWN_NETWORK = "This address only works on your own network, so other people can't reach it."
        const val OWN_VAULT = "That's your own Vault. It already keeps a copy of everything."
        const val PICK_ONE = "Turn on at least one."
        const val CHECKING = "Checking your relays…"
        const val UNCHECKED = "Your relays couldn't be checked just now, so nothing was changed."
        const val SAVING = "Saving…"
        const val KEPT_HERE = "The change is on this phone only."
        const val NO_FEED = "This relay's feed can't be opened here."
        const val STILL_SEEN = "Posts there from people you follow may still show up."
        fun already(name: String) = "$name is already in your lists. Tap it on the river, then Edit, to change it."
        fun blocked(name: String) = "You blocked $name. Unblock it in My Relays › Advanced first."
        fun removeTitle(name: String) = "Remove $name?"
        fun added(name: String) = "$name added"
        fun removed(name: String) = "$name removed"
        fun notYours(name: String) =
            "$name isn't in your lists, so there's nothing to remove. Nostr Vault uses it until you pick your own relays."

        fun stops(name: String, jobs: Set<Job>): String {
            val parts = JOBS.filter { it in jobs }.map {
                when (it) {
                    Job.READ -> "reading from"
                    Job.WRITE -> "posting to"
                    else -> "getting messages on"
                }
            }
            val said = if (parts.size < 2) parts.joinToString("") else parts.dropLast(1).joinToString(", ") + " and " + parts.last()
            return "You'll stop $said $name."
        }

        fun only(job: Job): String = when (job) {
            Job.WRITE -> "It's your only relay for posts. Add another one first, or nobody can read what you post."
            Job.READ -> "It's your only relay for reading. Add another one first, or replies and mentions won't reach you."
            else -> "It's your only relay for messages. Add another one first, or nobody can send you private messages."
        }

        fun title(job: Job): String = when (job) { Job.READ -> "Read"; Job.WRITE -> "Post"; else -> "Messages" }
        fun detail(job: Job): String = when (job) {
            Job.READ -> "Replies and mentions reach you here"
            Job.WRITE -> "People who follow you read your posts here"
            else -> "Private messages to you are sent here"
        }
    }

    /** Every row of [state] that is the river's relay [id]: a list may write one with a `?` part the river drops. */
    private fun rows(state: RelayDraft.State, id: String): List<RelayDraft.Row> =
        RelayDraft.rows(state).filter { !it.removed && RiverMap.key(it.entry.url) == id }

    /** What the account uses the river's relay [id] for. */
    fun jobs(state: RelayDraft.State, id: String): Set<Job> =
        rows(state, id).flatMapTo(LinkedHashSet()) { row -> row.jobs.filter { it in JOBS } }

    // Remove

    /** Out of every one of the account's three lists. Search and Import, this device's own, stay. */
    fun removing(state: RelayDraft.State, id: String): RelayDraft.State =
        rows(state, id).fold(state) { acc, row -> RelaysPageModel.removeFromAll(acc, row.entry.key) }

    /** Why the relay [id] can't be removed, null when it can: My Relays never saves an empty list either. */
    fun removeProblem(state: RelayDraft.State, id: String): String? {
        if (jobs(state, id).isEmpty()) return Words.notYours(RelayMatrix.label(id))
        val next = removing(state, id)
        val problem = RelaysPageModel.saveProblem(next) ?: return null
        val had = RelaysPageModel.saved(state)
        val left = RelaysPageModel.saved(next.copy(start = next.draft))
        val emptied = listOf(Job.WRITE, Job.READ, Job.DMS).firstOrNull { had[it].isNotEmpty() && left[it].isEmpty() }
        return emptied?.let(Words::only) ?: problem
    }

    // Add

    /** Why [typed] can't be added, null when it can. [vaults] are the account's own. */
    fun addProblem(typed: String, state: RelayDraft.State, blocked: List<String>, vaults: List<String>): String? {
        val url = address(typed) ?: return Words.NOT_AN_ADDRESS
        val id = RiverMap.key(url)
        val published = state.published.vaultRelays.mapNotNull { it.getOrNull(1) } + state.published.vaultInboxes
        return when {
            (vaults + published).any { it.isNotBlank() && RiverMap.key(it) == id } -> Words.OWN_VAULT
            !RelayDraft.listable(url) -> Words.OWN_NETWORK
            RelayBlocklist.isBlocked(url, blocked) -> Words.blocked(RelayMatrix.label(url))
            // One the app only put there itself isn't on a list of theirs yet: adding it makes it so.
            rows(state, id).any { row -> row.entry.section == RelayDraft.Section.YOURS && row.jobs.any { it in JOBS } } ->
                Words.already(RelayMatrix.label(url))
            else -> null
        }
    }

    /** What was typed as an address, null when it can't be one. */
    fun address(typed: String): String? {
        val url = RelayMatrix.relayURL(typed) ?: return null
        val uri = runCatching { java.net.URI(url) }.getOrNull() ?: return null
        val host = uri.host ?: return null
        // "nos" alone is a slip, not a relay; an IPv6 host has no dots.
        return url.takeIf { uri.rawUserInfo == null && ('.' in host || ':' in host || host == "localhost") }
    }

    /** On exactly [jobs] of the three lists, whatever the app used it for before. */
    fun adding(state: RelayDraft.State, url: String, jobs: Set<Job>): RelayDraft.State {
        val key = RelayMatrix.key(url)
        return JOBS.fold(RelayDraft.add(state, url, jobs)) { acc, job -> RelayDraft.set(acc, key, job, job in jobs) }
    }
}
