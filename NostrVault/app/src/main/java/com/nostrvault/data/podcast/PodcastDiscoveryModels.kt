package com.nostrvault.data.podcast

/**
 * What [PodcastDiscoveryIndex] reads: the fields of a Nostr event it needs,
 * so the pure logic runs in JVM tests. [PodcastDiscovery] builds these from
 * signature-checked events. Apple twin: PodcastDiscoveryModels.swift.
 */
data class PodcastDiscoveryEvent(
    val id: String,
    val pubkey: String,
    val createdAt: Long,
    val kind: Int,
    val tags: List<List<String>>,
    val content: String,
) {
    fun firstTag(name: String): List<String>? = tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotEmpty() }

    fun value(name: String): String? = firstTag(name)?.get(1)
}

/** The kinds discovery reads (design §6, §11 B5). */
object PodcastDiscoveryKind {
    /** Fountain-style notes on an episode or show (NIP-73 `i` tags). */
    const val NOTE = 1
    /** NIP-F4 episode, signed by the show's own key. */
    const val NATIVE_EPISODE = 54
    /** NIP-51 favorite podcasts: `url` (RSS) and `p` (NIP-F4 show) items. */
    const val FAVORITES = 10054
    /** NIP-F4 show metadata, signed by the show's own key. */
    const val NATIVE_SHOW = 10154
    /** NIP-57 zap receipt: a podcast boost when it carries NIP-73 tags ([PodcastBoosts]). */
    const val RECEIPT = 9735
    /** podstr episode. xray reuses 30054 for assessments, so only an event with an `audio` tag counts. */
    const val PODSTR_EPISODE = 30054

    val LISTS = listOf(FAVORITES, NATIVE_SHOW, NATIVE_EPISODE, PODSTR_EPISODE)
}

/** Why a person counts toward a row. Declared low to high, so `>` means better. */
enum class PodcastDiscoveryRing {
    /** Hop 2: one hop past your web, rationed ([com.nostrvault.data.model.WebGate.Verdict.LOOSE]). */
    CIRCLE,
    /** Your web: you, your follows, vouched hop 2 (INSIDE). */
    WEB,
}

/** People behind a row, newest first, each once, with the best ring. */
data class PodcastDiscoveryPeople(
    val pubkeys: List<String> = emptyList(),
    val ring: PodcastDiscoveryRing = PodcastDiscoveryRing.CIRCLE,
    val latest: Long = 0,
) {
    val count: Int get() = pubkeys.size

    fun add(pubkey: String, ring: PodcastDiscoveryRing, at: Long): PodcastDiscoveryPeople {
        val key = pubkey.lowercase()
        val keys = if (key in pubkeys) pubkeys else pubkeys + key
        val best = if (keys.size == 1 || ring > this.ring) ring else this.ring
        return PodcastDiscoveryPeople(keys, best, maxOf(latest, at))
    }
}

/**
 * An RSS feed someone listed (kind 10054 `url`) or linked (an `r` tag or a
 * link in a note). B6 fetches and parses it; until then it is only a URL.
 */
data class DiscoveredPodcastFeed(
    val url: String,
    val sources: Set<Source> = emptySet(),
    val people: PodcastDiscoveryPeople = PodcastDiscoveryPeople(),
) {
    enum class Source { FAVORITES, LINK }
    val id: String get() = url
}

/** A NIP-F4 show (its own key) or a podstr author's episodes. */
data class DiscoveredNostrShow(
    /** The key that signs the episodes. */
    val pubkey: String,
    val title: String? = null,
    val summary: String? = null,
    val imageUrl: String? = null,
    val website: String? = null,
    /** The 10154's NIP-73 `podcast:guid`, kept on edit. */
    val guid: String? = null,
    /** Hosts the show's 10154 names whose own 10064/10164 lists the show ([PodcastHostClaims]). */
    val hosts: List<String> = emptyList(),
    /** Hosts the 10154 names but whose own lists don't: shown as "claims host", never counted. */
    val claimedHosts: List<String> = emptyList(),
    /** Who signed episodes here or listed the show in a 10054 `p` item. */
    val people: PodcastDiscoveryPeople = PodcastDiscoveryPeople(),
    val episodes: List<NostrPodcastEpisode> = emptyList(),
) {
    val id: String get() = pubkey
}

/** One episode whose audio is on Nostr (kind 54 or podstr 30054). */
data class NostrPodcastEpisode(
    val eventId: String,
    val kind: Int,
    val pubkey: String,
    val title: String,
    val summary: String? = null,
    val audioUrl: String,
    val mimeType: String? = null,
    val byteSize: Long? = null,
    val duration: Int? = null,
    val published: Long,
    val imageUrl: String? = null,
    /** NIP-73 IDs the episode carries, so comments on its RSS twin match. */
    val podcastIds: List<PodcastId> = emptyList(),
    /** podstr's `d` tag, for the 30054 address. */
    val dTag: String? = null,
) {
    val id: String get() = eventId
}

/**
 * A show or episode people talked about with NIP-73 tags (Fountain-style
 * kind 1). Usually no audio and no RSS link (design §6): the row shows who
 * mentioned it and links out through [hint].
 */
data class PodcastMention(
    val podcastId: PodcastId,
    /** The show's ID when the note named it next to the episode. */
    val showId: PodcastId? = null,
    /** A web page for it, from the `i` tag (usually fountain.fm). */
    val hint: String? = null,
    val people: PodcastDiscoveryPeople = PodcastDiscoveryPeople(),
    val noteIds: List<String> = emptyList(),
) {
    val id: String get() = podcastId.value
}

/** Everything discovery found, sorted for display: web rows first, then more people, then newest. */
data class PodcastDiscoveryResult(
    val feeds: List<DiscoveredPodcastFeed> = emptyList(),
    val shows: List<DiscoveredNostrShow> = emptyList(),
    val mentions: List<PodcastMention> = emptyList(),
    /** "Boosted by people you follow" ([PodcastBoosts]), most boosters first. */
    val boosted: List<PodcastBoostRow> = emptyList(),
) {
    val isEmpty: Boolean get() = feeds.isEmpty() && shows.isEmpty() && mentions.isEmpty() && boosted.isEmpty()
}
