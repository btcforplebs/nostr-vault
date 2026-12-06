package com.nostrvault.data.podcast

import com.nostrvault.data.audio.AudioCommentTarget
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.data.audio.AudioZapRecipient

/**
 * The podcast an episode in the app's one player belongs to (Audio plan B8
 * follow-up), so the player can zap its podcaster as the episode page does.
 * Apple twin: Models/Audio/PlayerPodcast.swift.
 */
data class PlayerPodcast(
    val show: PodcastShowRef,
    val podcastId: PodcastId?,
    /** The episode's web page, the NIP-73 hint. */
    val link: String?,
) {
    /** What the zap names: NIP-73 `i`/`k` for the episode, when it has a guid. */
    val zapItem: AudioZapItem get() = AudioZapItem(podcastId?.let { AudioCommentTarget.Podcast(it, link) })

    /** The RSS feed to read the podcaster's npub from, for a feed show. */
    val feedUrl: String? get() = (show as? PodcastShowRef.Feed)?.url

    /** Who the player's zap pays, if anyone (see [PodcasterZap.podcaster]). */
    fun podcaster(linkedNpub: String?, verifiedHosts: List<String> = emptyList()): PlayerPodcaster? =
        PodcasterZap.podcaster(show, linkedNpub, verifiedHosts)

    companion object {
        fun of(episode: PodcastEpisodeRef) = PlayerPodcast(episode.show, episode.podcastId, episode.link)
    }
}

/** The person a podcast zap pays, and whether only the feed says so. */
data class PlayerPodcaster(val pubkey: String, val linkedByFeed: Boolean)

/** Who a podcast zap pays, for the show page, the episode page and the player alike. */
object PodcasterZap {
    /**
     * - an RSS show: the npub its feed names, checksum-checked. Anyone can put
     *   any npub in their own feed, so it is "linked by the feed", never verified (design §2);
     * - a Nostr show: its first **verified** host (their own 10064/10164 lists the show, [DiscoveredNostrShow.hosts]).
     *   Never the show key itself: its kind 0 `lud16` is show-signed, so a leaked show key could redirect every zap
     *   (Tron M1, F4).
     */
    fun podcaster(show: PodcastShowRef, linkedNpub: String?, verifiedHosts: List<String> = emptyList()): PlayerPodcaster? =
        when (show) {
            is PodcastShowRef.Feed -> AudioZapRecipient.podcasterHex(linkedNpub)?.let { PlayerPodcaster(it, linkedByFeed = true) }
            is PodcastShowRef.Nostr -> {
                val showKey = show.pubkey.lowercase()
                verifiedHosts.map { it.lowercase() }
                    .firstOrNull { it != showKey && PodcastDiscoveryIndex.isHexKey(it) }
                    ?.let { PlayerPodcaster(it, linkedByFeed = false) }
            }
        }

    /** The show's NIP-73 ID for its comments, likes and zaps: the feed's GUID, else the namespace's from its URL. */
    fun showId(feed: PodcastFeed, feedUrl: String): PodcastId = feed.id ?: PodcastId.Show(PodcastId.feedGuid(feedUrl))
}
