package com.nostrvault.relay

import kotlinx.coroutines.CancellationException

/**
 * The Relays page when the published lists aren't known (Relays review 11-28, low note). A list is known only when
 * both [RelayDraft.SETTLING_INDEXERS] answered, so with one of them on Never connect it never is: the note names that
 * relay instead of saying the relays didn't answer. A lookup that throws shows this phone's last copy, never an empty
 * list ("Nothing loaded yet" under the last-copy note).
 */
object RelayListsUnknownNote {
    /** The settling indexers on Never connect, as hosts: no list settles while one is. */
    fun blockedIndexers(blocked: (String) -> Boolean): List<String> =
        RelayDraft.SETTLING_INDEXERS.filter(blocked).map { RelayMatrix.key(it).substringAfter("://").trimEnd('/') }

    /** The amber note above Yours; null when both lists are known. */
    fun text(relayListKnown: Boolean, dmListKnown: Boolean, blockedIndexers: List<String>): String? {
        if (relayListKnown && dmListKnown) return null
        val lists = listOfNotNull("relay list".takeIf { !relayListKnown }, "DM inbox".takeIf { !dmListKnown }).joinToString(" or ")
        val keeps = "Yours shows the last copy this phone saw, and Save keeps those changes on this device."
        if (blockedIndexers.isEmpty()) return "Your relays didn't send your current $lists. $keeps"
        val one = blockedIndexers.size == 1
        return "${blockedIndexers.joinToString(" and ")} ${if (one) "is" else "are"} on your Never Connect list, and " +
            "your current $lists can't be checked without ${if (one) "it" else "them"}. $keeps To publish, take " +
            "${if (one) "it" else "them"} off Never Connect."
    }

    /** [lookup]'s lists, or [cached] (never known, so Save keeps edits on this device) when it throws. */
    suspend fun publishedOrCached(lookup: suspend () -> RelayDraft.Published, cached: () -> RelayDraft.Published): RelayDraft.Published =
        try {
            lookup()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            cached()
        }
}
