package com.nostrvault.service

import com.nostrvault.fips.FipsMediaRouter
import com.nostrvault.fips.HomeVaultRules

/**
 * The tags of the owner's next media server list (kind 10063). Normally a list no outside reader could use is not
 * published and the old one stays up. The one exception is the owner removing their last server on Media Servers:
 * then an empty list goes out, so other apps stop using the servers they left. Pure for the tests.
 */
internal object ServerListTags {
    /** [waitingMesh]: vaults on the old list that an empty one can't hold (NIP-F1), to list with the next public server. */
    data class Next(val tags: List<List<String>>, val waitingMesh: List<String> = emptyList())

    /**
     * [merged] is this device's servers with the [published] ones kept; [add] and [drop] the vaults chosen on Media
     * Servers. Null when nothing may go out. A public server another app added is kept, so the list isn't empty then.
     */
    fun next(
        merged: List<List<String>>,
        published: List<List<String>>,
        add: List<String>,
        drop: Collection<String>,
        clearing: Boolean,
    ): Next? {
        val servers = servers(merged)
        val other = merged.filter { it.isNotEmpty() && it[0] != "server" }
        HomeVaultRules.mergeServerList(servers, servers, add, drop)?.let { list ->
            return Next(list.map { listOf("server", it) } + other)
        }
        // [published] is empty when the account has no list, and the publish stops earlier when the lookup didn't settle.
        if (!clearing || servers(published).isEmpty()) return null
        val waiting = (servers.mapNotNull { FipsMediaRouter.meshNpubIn(it) } + add).distinct().filter { it !in drop }
        return Next(other, waiting)
    }

    private fun servers(tags: List<List<String>>) = tags.filter { it.size >= 2 && it[0] == "server" }.map { it[1] }
}
