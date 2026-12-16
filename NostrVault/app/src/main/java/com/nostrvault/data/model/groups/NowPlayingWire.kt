package com.nostrvault.data.model.groups

import com.nostrvault.data.model.QuoteRef
import com.nostrvault.data.model.ReactionWire
import com.nostrvault.service.audio.NostrTrack
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/**
 * Room music's "now playing" note (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md, Narrowed scope): one reliable LiveKit data
 * message on topic `nv.nowplaying`, plain UTF-8 and nothing else, as for room reactions ([ReactionWire]). The payload
 * is the song's link on one line: `nostr:naddr1…` of a Nostr song (36787 / 31337) or one `https://` URL, at most
 * 1024 characters. An empty payload means the sender stopped. The sender is the pubkey in the first 64 characters of
 * the packet's LiveKit identity, never the payload. Nothing is stored: the player sends its link again to each
 * newcomer. Pure. Apple twin: NowPlayingWire.swift; web: net/room-nowplaying.js.
 */
object NowPlayingWire {
    const val TOPIC = "nv.nowplaying"
    const val MAX_CHARS = 1_024
    private const val NADDR_PREFIX = "nostr:naddr1"

    sealed class Message {
        /** The sender stopped (empty payload). */
        object Stopped : Message()
        /** The sender is playing [link]. */
        data class Playing(val link: String) : Message()
    }

    /** What a now-playing link points at: a Nostr song's address, or a web file. */
    sealed class Link {
        data class Song(val coordinate: QuoteRef.Coordinate) : Link()
        data class Web(val url: String) : Link()
    }

    /** [link] when it may go on the wire: a song's `nostr:naddr1…` or an https URL out on the web. Else null. */
    fun valid(link: String?, decoder: QuoteRef.Decoder): String? =
        link?.takeIf { parse(it, decoder) != null }

    /** What [link] points at, or null when it is neither a song's naddr nor an https URL out on the web. */
    fun parse(link: String, decoder: QuoteRef.Decoder): Link? {
        if (link.isEmpty() || link.length > MAX_CHARS || link.any { it.isWhitespace() || it.isISOControl() }) return null
        if (link.startsWith(NADDR_PREFIX, ignoreCase = true)) {
            val c = runCatching { decoder.naddrToCoordinate(link.removePrefix("nostr:").removePrefix("NOSTR:")) }.getOrNull()
                ?: return null
            return if (c.kind in NostrTrack.KINDS) Link.Song(c) else null
        }
        // Same rule as a custom emoji image: https only, never localhost, a LAN name or an internal IP literal.
        return ReactionWire.imageUrl(link)?.let { Link.Web(it) }
    }

    /** The payload for playing [link] (null when it can't be sent), or for stopping ([link] null). */
    fun encode(link: String?, decoder: QuoteRef.Decoder): ByteArray? {
        if (link == null) return ByteArray(0)
        return valid(link, decoder)?.toByteArray(Charsets.UTF_8)
    }

    /** A received packet's message, or null: another topic, too long, not UTF-8, or a link that isn't one. */
    fun decode(payload: ByteArray?, topic: String?, decoder: QuoteRef.Decoder): Message? {
        if (topic != TOPIC || payload == null || payload.size > MAX_CHARS * 4) return null
        if (payload.isEmpty()) return Message.Stopped
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(payload)).toString()
        } catch (_: CharacterCodingException) {
            return null
        }
        return valid(text, decoder)?.let { Message.Playing(it) }
    }

    /** Who is playing, by pubkey, with when it started; the newest one wins when two raced. */
    data class Entry(val pubkey: String, val link: String, val atMs: Long)

    /** [entries] after [message] from [pubkey] at [nowMs]. */
    fun apply(entries: List<Entry>, pubkey: String, message: Message, nowMs: Long): List<Entry> {
        val others = entries.filter { it.pubkey != pubkey }
        return when (message) {
            Message.Stopped -> others
            is Message.Playing -> others + Entry(pubkey, message.link, nowMs)
        }
    }

    /** The one to show: the newest. */
    fun shown(entries: List<Entry>): Entry? = entries.maxByOrNull { it.atMs }

    /** A file name to show for a web link: its last path part without the extension, else "Song". */
    fun webTitle(url: String): String {
        val name = runCatching { java.net.URI(url).path }.getOrNull().orEmpty().substringAfterLast('/')
        val decoded = runCatching { java.net.URLDecoder.decode(name, "UTF-8") }.getOrDefault(name)
        val bare = decoded.substringBeforeLast('.').trim()
        // A Blossom blob is named by its sha256: no use as a title.
        return if (bare.isEmpty() || (bare.length == 64 && bare.all { it in "0123456789abcdefABCDEF" })) "Song" else bare.take(80)
    }
}
