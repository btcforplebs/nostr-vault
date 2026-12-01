package com.nostrvault.data.podcast

/**
 * One Nostr show (NIP-F4 10154 + 54, or podstr 30054) built from that key's
 * own events, for a show the user subscribed to. Discovery judges people by
 * the WoT gate; a show you subscribed to is shown because you chose it.
 * Apple twin: PodcastNostrShowBuilder.swift.
 */
object PodcastNostrShowBuilder {
    fun show(pubkey: String, events: List<PodcastDiscoveryEvent>): DiscoveredNostrShow {
        val key = pubkey.lowercase()
        var show = DiscoveredNostrShow(key)
        val own = events.filter { it.pubkey.lowercase() == key }
        own.filter { it.kind == PodcastDiscoveryKind.NATIVE_SHOW }.maxByOrNull { it.createdAt }?.let { meta ->
            show = show.copy(
                title = meta.value("title") ?: meta.value("name"),
                summary = meta.value("description") ?: meta.content.ifEmpty { null },
                imageUrl = meta.value("image"),
                website = meta.value("website"),
                hosts = PodcastDiscoveryIndex.hosts(meta),
            )
        }
        val episodes = mutableListOf<NostrPodcastEpisode>()
        // podstr episodes are replaceable: newest per `d`.
        val podstr = HashMap<String, PodcastDiscoveryEvent>()
        val seen = HashSet<String>()
        for (e in own) {
            when (e.kind) {
                PodcastDiscoveryKind.NATIVE_EPISODE -> {
                    if (!seen.add(e.id)) continue
                    PodcastDiscoveryIndex.episode(e)?.let(episodes::add)
                }
                PodcastDiscoveryKind.PODSTR_EPISODE -> {
                    val d = e.value("d") ?: ""
                    val old = podstr[d]
                    if (old != null && old.createdAt >= e.createdAt) continue
                    podstr[d] = e
                }
            }
        }
        episodes += podstr.values.mapNotNull(PodcastDiscoveryIndex::episode)
        return show.copy(episodes = episodes.sortedByDescending { it.published })
    }
}
