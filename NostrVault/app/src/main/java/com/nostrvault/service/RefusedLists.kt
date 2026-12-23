package com.nostrvault.service

import com.nostrvault.service.ContactManager.ListCopy

/**
 * Follow lists signed here that every relay the account names refused, each with the real list it was built on. One
 * kept as "the list we know" is newer than the real one, so the next follow was built on it and published it (Tron,
 * #4130). The vault, another Write relay or a desktop Vault can still hold one (Tron, #4135), so every list found is
 * checked here before it counts.
 */
internal class RefusedLists {
    /** Never to another refused list: [refused] looks through those. */
    private val builtOn = LinkedHashMap<ListCopy, ListCopy>()

    @Synchronized
    fun refused(list: ListCopy, base: ListCopy) {
        val real = builtOn[base] ?: base
        // Lists signed on top of [list] before its refusal came back go under it too.
        for ((later, under) in builtOn.toMap()) if (under == list) builtOn[later] = real
        builtOn[list] = real
    }

    @Synchronized
    fun isRefused(list: ListCopy): Boolean = list in builtOn

    /** [known], or the real list under it when it was refused; null when there was none. */
    @Synchronized
    fun settled(known: ListCopy?): ListCopy? {
        val under = builtOn[known ?: return null] ?: return known
        return under.takeIf { it.createdAt > 0 }
    }

    /**
     * [lookup] without the refused lists: the newest copy a relay sent that isn't one. Another device may have
     * published a list since the one under the refused, on a relay that never saw the refused one.
     */
    fun real(lookup: NostrService.ReplaceableLookup): NostrService.ReplaceableLookup {
        if (lookup.event == null || !isRefused(lookup.event.asListCopy())) return lookup
        val sent = lookup.newestBy.filterValues { !isRefused(it.asListCopy()) }
        val newest = sent.values.maxByOrNull { it.createdAt }
        return lookup.copy(event = newest, from = sent.filterValues { it.id == newest?.id }.keys)
    }

    /** What a list by [owner] built on one from [base] must be dated: after the refused ones too, or a relay holding one would keep it. */
    @Synchronized
    fun notBefore(owner: String, base: Long): Long =
        maxOf(base, builtOn.keys.filter { it.owner == owner }.maxOfOrNull { it.createdAt } ?: 0L) + 1
}

internal fun NostrEvent.asListCopy() = ListCopy(pubkey, tags, content, createdAt)

/** Every relay refused [list], built on [base]: what the app builds the next one on is the last real list again. */
internal fun FeedService.listRefused(list: ListCopy, base: ListCopy) {
    refusedLists.refused(list, base)
    knownContactList = refusedLists.settled(knownContactList)
}
