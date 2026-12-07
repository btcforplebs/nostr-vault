package com.nostrvault.data.audio

import com.nostrvault.data.podcast.AudioEventTemplate
import com.nostrvault.service.audio.PublishedAudio
import java.util.UUID

/**
 * A song as kind 36787 under the owner's own npub (F4 design §1c, call 5). The tags are the ones our Music tab reads
 * ([com.nostrvault.service.audio.NostrTrack.parse]), which is what Wavlake, gruuv and others write; there is no
 * merged NIP. An edit is a re-publish with the same `d`. Apple twin `MusicTrackBuilder.swift`.
 */
object MusicTrackBuilder {
    const val KIND = 36787

    data class Song(
        /** Kept across edits. */
        val d: String,
        val title: String,
        val artist: String? = null,
        val album: String? = null,
        val image: String? = null,
        val audio: PublishedAudio,
        val genres: List<String> = emptyList(),
        /** Lyrics or notes. */
        val notes: String = "",
        /** Who zaps pay (NIP-57 `zap` tags); empty pays the poster. */
        val zapSplits: List<ZapSplit> = emptyList(),
    )

    fun newD(): String = UUID.randomUUID().toString().lowercase()

    fun song(s: Song): AudioEventTemplate {
        val tags = mutableListOf(listOf("d", s.d), listOf("title", s.title))
        s.artist?.takeIf { it.isNotEmpty() }?.let { tags += listOf("artist", it) }
        s.album?.takeIf { it.isNotEmpty() }?.let { tags += listOf("album", it) }
        s.image?.takeIf { it.isNotEmpty() }?.let { tags += listOf("image", it) }
        s.audio.primary?.let { tags += listOf("url", it) }
        if (s.audio.imeta.isNotEmpty()) tags += s.audio.imeta
        s.audio.fallbacks.forEach { tags += listOf("fallback", it) }
        s.audio.duration?.let { tags += listOf("duration", it.toString()) }
        s.genres.filter { it.isNotEmpty() }.forEach { tags += listOf("t", it.lowercase()) }
        tags += ZapSplits.tags(s.zapSplits, com.nostrvault.relay.RelayConfiguration.FALLBACK_RELAYS.first())
        val by = s.artist?.takeIf { it.isNotEmpty() }?.let { " by $it" }.orEmpty()
        tags += listOf("alt", "Song: ${s.title}$by")
        return AudioEventTemplate(KIND, s.notes, tags)
    }
}
