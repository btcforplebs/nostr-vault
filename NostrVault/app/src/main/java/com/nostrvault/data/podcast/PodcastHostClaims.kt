package com.nostrvault.data.podcast

/**
 * Who really hosts a NIP-F4 show (audio hosting plan R0,
 * RESEARCH/NV_AUDIO_HOSTING_F4_2026_12_05.md §5). Pure, so JVM tests run it.
 *
 * A show's 10154 names hosts with `p` tags, but the show key signs that list,
 * so any show can name anyone. F4 says a host must be checked against the
 * host's own list of shows: kind 10064, which the F4 prose and nips PR 2535
 * call 10164. Until that settles both are read and the newest of the two wins.
 * - verified host: their newest 10064/10164 lists the show. Counts toward the WoT ring.
 * - claimed host: named by the show only. Shown as "claims host", counts for nothing.
 *
 * Kind 54 is a regular event, so an edit is a new 54 with the same `i` item
 * guid: readers keep the newest per show and guid. A 54 with no guid stands alone.
 * Web twin: podcast-host-claims.js; Apple twin: PodcastHostClaims.swift.
 */
object PodcastHostClaims {
    const val AUTHORED_PODCASTS = 10064
    const val AUTHORED_PODCASTS_ALT = 10164
    val OWNER_LIST_KINDS = listOf(AUTHORED_PODCASTS, AUTHORED_PODCASTS_ALT)

    fun isOwnerList(kind: Int): Boolean = kind in OWNER_LIST_KINDS

    /** Hosts split by their own lists. */
    data class Claims(val hosts: List<String> = emptyList(), val claimed: List<String> = emptyList())

    /** True when [e] should replace [old]: newer, or the same second and the lower id. */
    fun isNewer(e: PodcastDiscoveryEvent, old: PodcastDiscoveryEvent?): Boolean =
        old == null || e.createdAt > old.createdAt || (e.createdAt == old.createdAt && e.id < old.id)

    /** Keeps [e] in [lists] (author -> event) when it is that author's newest 10064/10164 so far. */
    fun keep(lists: MutableMap<String, PodcastDiscoveryEvent>, e: PodcastDiscoveryEvent) {
        if (!isOwnerList(e.kind)) return
        val author = e.pubkey.lowercase()
        if (isNewer(e, lists[author])) lists[author] = e
    }

    /** Author -> newest 10064/10164 among [events]. */
    fun ownerLists(events: Iterable<PodcastDiscoveryEvent>): Map<String, PodcastDiscoveryEvent> =
        HashMap<String, PodcastDiscoveryEvent>().also { m -> events.forEach { keep(m, it) } }

    /** The show keys a list names. */
    fun listedShows(list: PodcastDiscoveryEvent?): Set<String> =
        list?.tags.orEmpty().mapNotNull { t ->
            if (t.size >= 2 && t[0] == "p") t[1].lowercase().takeIf(PodcastDiscoveryIndex::isHexKey) else null
        }.toSet()

    /** Hosts a 10154 names with `p` tags, each once, in order. */
    fun namedHosts(meta: PodcastDiscoveryEvent?): List<String> =
        meta?.tags.orEmpty().mapNotNull { t ->
            if (t.size >= 2 && t[0] == "p") t[1].lowercase().takeIf(PodcastDiscoveryIndex::isHexKey) else null
        }.distinct()

    /** The show's hosts, split by each host's newest 10064/10164. The show's own key is never its own host. */
    fun claims(meta: PodcastDiscoveryEvent?, lists: Map<String, PodcastDiscoveryEvent>): Claims {
        val show = meta?.pubkey?.lowercase() ?: return Claims()
        val (hosts, claimed) = namedHosts(meta).filter { it != show }.partition { show in listedShows(lists[it]) }
        return Claims(hosts, claimed)
    }

    /** The episode's item guid (`i` podcast:item:guid:…), or null. */
    fun itemGuid(e: PodcastDiscoveryEvent): String? =
        PodcastId.allInTags(e.tags).firstOrNull { it.first is PodcastId.Episode }?.first?.guid

    /** The key a 54 is kept under: show + item guid when it has one, else its own id. */
    fun episodeKey(e: PodcastDiscoveryEvent): String =
        itemGuid(e)?.let { "${e.pubkey.lowercase()}:guid:$it" } ?: "id:${e.id}"

    /** Newest 54 per show and item guid, in first-seen order of the keys. */
    fun newestPerGuid(events: Iterable<PodcastDiscoveryEvent>): List<PodcastDiscoveryEvent> {
        val kept = LinkedHashMap<String, PodcastDiscoveryEvent>()
        for (e in events) {
            val k = episodeKey(e)
            if (isNewer(e, kept[k])) kept[k] = e
        }
        return kept.values.toList()
    }
}
