package com.nostrvault.relay

/**
 * "Use your published lists" on Settings › Relays (nostr-vault #3939 step 5). Before #3939 a Save made while an added
 * account was active edited the owner's one device copy and stamped it "now", so the owner's published kind 10002 /
 * 10050, older than that stamp, were never adopted again and a restart couldn't fix it. The page offers this when the
 * device's copy is held or stamped after the published list it found ([offered]); taking it makes the published
 * lists this device's copy again ([adopting]). Pure, so it is tested without a phone.
 */
object RelayListRepair {

    /**
     * Whether the page offers the repair for the account in [view] ([relayView]): a list that was found and is known
     * from the lookup, while this device's copy is held here or stamped after it, and differs from it.
     */
    fun offered(view: HavenConfig, published: RelayDraft.Published): Boolean =
        relayListOffered(view, published) || dmListOffered(view, published)

    private fun relayListOffered(view: HavenConfig, p: RelayDraft.Published): Boolean {
        val at = p.relayListAt ?: return false
        if (!p.relayListKnown || (p.read.isEmpty() && p.write.isEmpty())) return false
        val after = view.relayListHeldAt != null || (view.relayListUpdatedAt ?: 0L) > at
        val lists = RelayMatrix.lists(view)
        return after && (keys(lists.read) != keys(p.read) || keys(lists.write) != keys(p.write))
    }

    private fun dmListOffered(view: HavenConfig, p: RelayDraft.Published): Boolean {
        val at = p.dmListAt ?: return false
        if (!p.dmListKnown || p.dms.isEmpty()) return false
        val after = view.dmRelaysHeldAt != null || (view.dmRelaysUpdatedAt ?: 0L) > at
        return after && keys(view.dmRelays) != keys(p.dms)
    }

    /**
     * [view] with the published lists as its Read, Write and DM relays, stamped with their created_at and no longer
     * held. Only a list that was found and known is taken, and a side that comes back empty keeps what it had;
     * the result is [view] itself when nothing is taken.
     */
    fun adopting(view: HavenConfig, p: RelayDraft.Published): HavenConfig {
        var next = view
        val relayAt = p.relayListAt
        if (p.relayListKnown && relayAt != null && (p.read.isNotEmpty() || p.write.isNotEmpty())) {
            next = next.copy(
                feedRelays = p.read.ifEmpty { next.feedRelays },
                blastrRelays = p.write.ifEmpty { next.blastrRelays },
                relayListUpdatedAt = relayAt,
                relayListHeldAt = null,
            )
        }
        val dmAt = p.dmListAt
        if (p.dmListKnown && dmAt != null && p.dms.isNotEmpty()) {
            next = next.copy(dmRelays = p.dms, dmRelaysUpdatedAt = dmAt, dmRelaysHeldAt = null)
        }
        return next
    }

    private fun keys(list: List<String>): Set<String> = list.map(RelayMatrix::key).toSet()
}
