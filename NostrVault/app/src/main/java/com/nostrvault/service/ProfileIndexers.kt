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

    /** A fetched kind 0 dated [fetched] replaces the held one (dated [held]) only when newer. */
    fun isNewer(fetched: Long, held: Long?): Boolean = held == null || fetched > held

    private fun key(url: String) = url.trim().lowercase().trimEnd('/')
}
