package com.nostrvault.service

/**
 * The profile indexers your kind 0 also goes to, and that Edit Profile and
 * the Wallet's lightning address read the newest kind 0 from. On 2026-12-15 a
 * lud16 change reached purplepag.es but not relay.primal.net, so the editor,
 * reading the old copy back, looked like the save hadn't happened.
 * Apple twin: `RelayConfiguration.profileIndexerRelays`.
 */
object ProfileIndexers {
    val RELAYS = listOf("wss://purplepag.es", "wss://relay.primal.net")

    /** The indexers a just-signed [kind] still has to go to beyond [already]: none unless it is a kind 0. */
    fun extraTargets(kind: Int, already: List<String>): List<String> {
        if (kind != 0) return emptyList()
        val seen = already.map(::key).toMutableSet()
        return RELAYS.filter { seen.add(key(it)) }
    }

    /** Where the newest kind 0 is looked up: the account's own relays, then the indexers. */
    fun lookupRelays(ownerRelays: List<String>): List<String> {
        val seen = mutableSetOf<String>()
        return (ownerRelays + RELAYS).filter { seen.add(key(it)) }
    }

    /** The most of an author's own write relays a kind 0 lookup asks. */
    const val MAX_AUTHOR_RELAYS = 6

    /**
     * Where someone else's newest kind 0 is looked up: their own write relays
     * (kind 10002) first, then the indexers, then a few of ours. A person with
     * few relays may only have put a lud16 change on their own ones.
     */
    fun authorLookupRelays(authorWrite: List<String>, ownRead: List<String>): List<String> {
        val seen = mutableSetOf<String>()
        return (authorWrite.take(MAX_AUTHOR_RELAYS) + RELAYS + ownRead.take(3)).filter { it.isNotBlank() && seen.add(key(it)) }
    }

    /** [RELAYS] that didn't serve the newest copy ([servedBy]): where an unchanged event still has to go. */
    fun missingFrom(servedBy: Collection<String>): List<String> {
        val have = servedBy.map(::key).toSet()
        return RELAYS.filter { key(it) !in have }
    }

    /** One relay in someone's kind 10002: [write] = their posts go there, [read] = their mentions. */
    data class RelayRow(val url: String, val write: Boolean, val read: Boolean)

    /** Their relays from the read and write halves of a kind 10002, write relays first, each once. */
    fun relayRows(read: List<String>, write: List<String>): List<RelayRow> {
        val readKeys = read.map(::key).toSet()
        val writeKeys = write.map(::key).toSet()
        val seen = mutableSetOf<String>()
        return (write + read).filter { seen.add(key(it)) }.map { RelayRow(it, key(it) in writeKeys, key(it) in readKeys) }
    }

    /**
     * What Save says once the relays answered: how many took the profile and
     * which indexers did. [thin] when fewer than 2 took it, so others may
     * still see the old one.
     */
    data class Reach(val message: String, val thin: Boolean)

    fun reach(accepted: Collection<String>): Reach {
        val keys = accepted.map(::key).toSet()
        val n = keys.size
        val names = RELAYS.filter { key(it) in keys }.map(::indexerName)
        val including = when (names.size) {
            0 -> ""
            1 -> ", including ${names[0]}"
            else -> ", including ${names.dropLast(1).joinToString(", ")} and ${names.last()}"
        }
        if (n < 2) return Reach("Saved to only $n relay$including. Others may still see your old profile.", thin = true)
        return Reach("Saved to $n relays$including", thin = false)
    }

    private fun indexerName(url: String) = if (key(url).contains("primal")) "Primal" else key(url).removePrefix("wss://")

    /** A fetched kind 0 dated [fetched] replaces the held one (dated [held]) only when newer. */
    fun isNewer(fetched: Long, held: Long?): Boolean = held == null || fetched > held

    internal fun key(url: String) = url.trim().lowercase().trimEnd('/')
}
