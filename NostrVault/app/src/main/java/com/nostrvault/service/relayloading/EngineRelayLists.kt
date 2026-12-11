package com.nostrvault.service.relayloading

import com.nostrvault.service.NostrService
import kotlinx.coroutines.flow.update

/**
 * Other people's relay lists from the engine's directory (lane D-L): one
 * store of 10002/10050 for everyone, fetched once per 24 h in batches,
 * instead of a lookup REQ per screen per person. The answers fill the same
 * maps the old lookups filled ([NostrService.relayLists] read,
 * [NostrService.outboxRelays] write, [NostrService.dmRelayLists] DM), so
 * every caller reads them as before.
 *
 * This device's own accounts keep the old lookup: adopting the owner's list
 * needs the event's created_at, which the directory doesn't hand back.
 */
internal object EngineRelayLists {
    /** The pubkeys the directory can answer for: not this device's accounts. */
    fun others(service: NostrService, pubkeys: Collection<String>): List<String> {
        val own = service.configStore.config.value.allAccountNpubs()
            .mapNotNull { service.npubToHex(it)?.lowercase() }.toSet()
        return pubkeys.filter { it.isNotBlank() && it.lowercase() !in own }.distinct()
    }

    /**
     * Asks the directory for [pubkeys] and files the answers. False when the
     * engine couldn't answer, so the caller looks the old way. A pubkey with
     * no list stays unfilled; the directory remembers that for an hour.
     */
    suspend fun fill(service: NostrService, pubkeys: Collection<String>): Boolean {
        if (pubkeys.isEmpty()) return true
        val lists = EngineLoads.relayListsFor(pubkeys) ?: return false
        apply(service, lists)
        service.relayListChecks.stamp(pubkeys.toList(), System.currentTimeMillis() / 1000)
        return true
    }

    /**
     * Files [lists] into the lookup maps, one copy of each map. Only pubkeys
     * a map doesn't hold yet: a list that came in on a socket carries its
     * created_at ([NostrService.relayListCreatedAt]) and is never replaced
     * by an answer without one.
     */
    fun apply(service: NostrService, lists: Map<String, RelayLists>) {
        fun pick(sel: (RelayLists) -> List<String>?) =
            lists.mapNotNull { (pk, l) -> sel(l)?.takeIf { it.isNotEmpty() }?.let { pk to it } }.toMap()
        val read = pick { it.read }
        val write = pick { it.write }
        val dm = pick { it.dm }
        if (read.isNotEmpty()) service._relayLists.update { held -> read.filterKeys { it !in held } + held }
        if (write.isNotEmpty()) service._outboxRelays.update { held -> write.filterKeys { it !in held } + held }
        if (dm.isNotEmpty()) service._dmRelayLists.update { held -> dm.filterKeys { it !in held } + held }
    }
}
