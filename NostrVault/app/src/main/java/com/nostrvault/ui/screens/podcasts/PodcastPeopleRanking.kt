package com.nostrvault.ui.screens.podcasts

/** One show on the page, as the people shelf reads it. */
data class PodcastPeopleShow(
    /** The row's `people.pubkeys`: who listed, linked or shared it. */
    val sharers: List<String> = emptyList(),
    /** A Nostr show's own key; null for an RSS feed. */
    val signer: String? = null,
    /** The show's 10154 `p` tags. */
    val hosts: List<String> = emptyList(),
)

/** A person for "Podcasters to follow": how many shows they share, sign or host. */
data class PodcastPerson(val pubkey: String, val shows: Int)

/**
 * "Podcasters to follow" (RESEARCH/NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2 + §6):
 * people behind the page's shows that you don't follow yet, ranked by how
 * many shows each shares, signs or hosts. Pure, so its cases match the twins:
 * Apple PodcastPeopleRanking.swift, web podcast-people.js (`podcastPeople`).
 */
object PodcastPeopleRanking {
    const val CAP = 20
    /** Fewer people than this and the shelf hides. */
    const val MIN = 2

    private val HEX64 = Regex("^[0-9a-f]{64}$")

    fun rank(
        shows: List<PodcastPeopleShow>,
        me: String?,
        follows: Collection<String>,
        blocked: Collection<String>,
        cap: Int = CAP,
    ): List<PodcastPerson> {
        val skip = (follows + blocked + listOfNotNull(me)).mapTo(HashSet()) { it.lowercase() }
        // Insertion order is first-seen order: show order, then sharers, signer, hosts.
        val counts = LinkedHashMap<String, Int>()
        for (show in shows) {
            val people = (show.sharers + listOfNotNull(show.signer) + show.hosts)
                .map { it.trim().lowercase() }
                .filter { HEX64.matches(it) && it !in skip }
                .distinct()
            for (p in people) counts[p] = (counts[p] ?: 0) + 1
        }
        if (counts.size < MIN) return emptyList()
        // sortedByDescending is stable, so ties keep first-seen order.
        return counts.entries.map { PodcastPerson(it.key, it.value) }.sortedByDescending { it.shows }.take(cap)
    }

    /** The shelf's input from the page's discovered rows. */
    fun shows(rows: List<PodcastsFound>): List<PodcastPeopleShow> = rows.map { row ->
        when (row) {
            is PodcastsFound.Nostr -> PodcastPeopleShow(row.show.people.pubkeys, row.show.pubkey, row.show.hosts)
            is PodcastsFound.Feed -> PodcastPeopleShow(row.feed.people.pubkeys)
        }
    }
}
