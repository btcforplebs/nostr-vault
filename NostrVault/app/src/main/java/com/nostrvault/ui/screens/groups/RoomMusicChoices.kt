package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.QuoteRef
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.data.music.WavlakeTrack
import com.nostrvault.relay.HavenQuoteDecoder
import com.nostrvault.service.audio.AudioSource
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.groups.RoomMusicChoice
import com.nostrvault.service.music.PlayerTrack

/**
 * What "Play in room" sends for a song from the Audio tab or the player (room music step 2): the audio to mix in,
 * and the room's `nv.nowplaying` link. A Nostr song's link is its `nostr:naddr1…`; a Wavlake song's is its
 * wavlake.com track page, which the room draws as the playable Wavlake card. Pure apart from the naddr encoder.
 */
object RoomMusicChoices {
    fun nostr(song: NostrTrack, artist: String?, naddr: (String) -> String? = ::encodeNaddr): RoomMusicChoice =
        RoomMusicChoice(
            title = title(song.title, artist),
            link = naddr(song.address)?.let { "nostr:$it" },
            file = null,
            url = song.audioUrl,
        )

    fun wavlake(t: WavlakeTrack, decoder: QuoteRef.Decoder = HavenQuoteDecoder): RoomMusicChoice =
        RoomMusicChoice(title(t.title, t.artist), NowPlayingWire.valid(t.pageUrl, decoder), file = null, url = t.mediaUrl)

    /**
     * What the player's current item plays into the room, or null for what can't go: a live stream, a minimized
     * clip or web page, a podcast episode.
     */
    fun of(p: PlayerTrack, decoder: QuoteRef.Decoder = HavenQuoteDecoder, naddr: (String) -> String? = ::encodeNaddr): RoomMusicChoice? {
        if (p.isLive || p.isVideo || p.isWeb || p.podcast != null || p.source is AudioSource.Episode) return null
        if (!p.audioUrl.startsWith("https://") && !p.audioUrl.startsWith("http://")) return null
        val link = when (val s = p.source) {
            is AudioSource.NostrTrack -> naddr(s.address)?.let { "nostr:$it" }
            else -> p.wavlake?.pageUrl ?: p.audioUrl
        }?.let { NowPlayingWire.valid(it, decoder) }
        return RoomMusicChoice(title(p.title, p.artist), link, file = null, url = p.audioUrl)
    }

    /** "Song · Artist", or just the song. */
    fun title(song: String, artist: String?): String =
        listOfNotNull(song.trim().ifEmpty { "Song" }, artist?.trim()?.takeIf { it.isNotEmpty() }).joinToString(" · ")

    private fun encodeNaddr(address: String): String? = com.nostrvault.ui.screens.audio.NostrSongShare.naddr(address)
}
