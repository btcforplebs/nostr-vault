package com.nostrvault.service.relayloading

import com.nostrvault.service.DMRelayBook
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
     * Files [lists] into the lookup maps, one copy of each map. The
     * directory keeps the newest list per person (fresh for 24 h), so its
     * answer replaces what we hold, refreshing lists saved on disk long ago.
     * Except a 10002 that came in on a socket this session: that one carries
     * its created_at ([NostrService.relayListCreatedAt]) and stays.
     * A 10050 goes by its own date ([DMRelayBook]): the directory can hold an
     * older one than we do, and its answer is no check of the relays.
     */
    fun apply(service: NostrService, lists: Map<String, RelayLists>) {
        val dated = { pk: String -> service.relayListCreatedAt[pk] != null }
        service._relayLists.update { merge(it, lists, dated) { l -> l.read } }
        service._outboxRelays.update { merge(it, lists, dated) { l -> l.write } }
        service.dmRelayBook.offer(lists.mapValues { (_, l) -> DMRelayBook.Found(l.dm.orEmpty(), l.dmAt) })
    }

    /**
     * [held] with [lists]' non-empty [sel] lists put in, except for pubkeys
     * [keepHeld] says to leave; [held] itself when nothing changes.
     */
    internal fun merge(
        held: Map<String, List<String>>,
        lists: Map<String, RelayLists>,
        keepHeld: (String) -> Boolean,
        sel: (RelayLists) -> List<String>?,
    ): Map<String, List<String>> {
        val put = lists.mapNotNull { (pk, l) ->
            val new = sel(l)?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            if (held[pk] == new || (pk in held && keepHeld(pk))) null else pk to new
        }
        return if (put.isEmpty()) held else held + put
    }
}
