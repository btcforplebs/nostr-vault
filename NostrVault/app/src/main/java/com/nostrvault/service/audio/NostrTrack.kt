package com.nostrvault.service.audio

import java.net.URI

/**
 * A song posted on Nostr (Audio plan B3): kind 36787 (the music-track kind Wavlake, gruuv, sunami, nostria and
 * Amethyst write) or a zapstr-style 31337 that carries an audio link. Kind 1808 is left out: it is mostly voice notes
 * now (Nosis "Audio Note"), not songs (live sample 2026-12-01). iOS: Models/Audio/NostrTrack.swift.
 */
data class NostrTrack(
    val eventId: String,
    val kind: Int,
    val pubkey: String,
    val d: String,
    val createdAt: Long,
    val title: String,
    val artist: String?,
    val album: String?,
    val audioUrl: String,
    /** Other copies of the same file (BUD-01 `fallback` tags, imeta urls). */
    val fallbacks: List<String>,
    val artworkUrl: String?,
    /** Seconds. */
    val duration: Int?,
    /** The Wavlake track id when Wavlake posted it (its `d` is the track UUID), so a song shows once. */
    val wavlakeId: String?,
    /** A paywalled Wavlake song: [audioUrl] is its 40 s preview. */
    val isPreview: Boolean,
    /** Where the full song lives, for a preview. */
    val pageUrl: String?,
    /** Its `t` tags, lowercase, so a muted hashtag hides it. */
    val hashtags: List<String> = emptyList(),
    /** gruuv's `track_number` / `disc_number` ("3" or "3/12"), so an album plays in order. */
    val trackNumber: Int? = null,
    val discNumber: Int? = null,
    /**
     * Soft-deleted: gruuv re-publishes a song with a bare `["deleted"]` tag. Kept through parsing so the newest
     * version of its address wins over an older live copy on another relay, then dropped by [latest].
     */
    val deleted: Boolean = false,
    /** Who a zap pays instead of the author (NIP-57 `zap` tags); empty pays [pubkey]. */
    val zapSplits: List<com.nostrvault.data.audio.ZapSplit> = emptyList(),
    /** Its `zap` tags as written, for boosts and streaming sats ([com.nostrvault.data.audio.SongValueSplit]). */
    val zapTags: List<List<String>> = emptyList(),
) {
    /** `kind:pubkey:d`, the address comments and zaps point at. */
    val address: String get() = "$kind:$pubkey:$d"

    companion object {
        val KINDS = listOf(36787, 31337)
        private val AUDIO_EXT = setOf("mp3", "m4a", "aac", "ogg", "oga", "opus", "flac", "wav", "mp4")

        /** Null for anything that is not a playable song: no `d`, no http(s) audio link, no title, a reused 31337. */
        fun parse(kind: Int, eventId: String, pubkey: String, createdAt: Long, tags: List<List<String>>): NostrTrack? {
            if (kind !in KINDS) return null
            fun first(name: String): String? =
                tags.firstOrNull { it.size >= 2 && it[0] == name && it[1].isNotBlank() }?.get(1)?.trim()
            val d = first("d") ?: return null
            val links = mutableListOf<String>()
            fun add(raw: String?) { webUrl(raw)?.let { if (it !in links) links.add(it) } }
            add(first("url"))
            add(first("media"))
            for (tag in tags) {
                if (tag.firstOrNull() != "imeta") continue
                val fields = imetaFields(tag)
                val url = fields["url"] ?: continue
                val mime = fields["m"]
                if (mime != null && mime.startsWith("audio/")) add(url) else if (mime == null && isAudioPath(url)) add(url)
            }
            for (tag in tags) if (tag.size >= 2 && tag[0] == "fallback") add(tag[1])
            // The first link must be audio: an image-only 31337 is not a song.
            val audio = links.firstOrNull { isAudioPath(it) || hostOf(it)?.endsWith("wavlake.com") == true }
                ?: (if (kind == 36787) links.firstOrNull() else null) ?: return null
            val title = first("title") ?: first("subject") ?: return null
            val isWavlake = first("client") == "wavlake" || hostOf(audio)?.endsWith("wavlake.com") == true
            val preview = first("access_mode") == "paywall" || audio.contains("preview=true")
            return NostrTrack(
                eventId = eventId, kind = kind, pubkey = pubkey.lowercase(), d = d, createdAt = createdAt,
                title = title, artist = first("artist"), album = first("album"),
                audioUrl = audio, fallbacks = links.filter { it != audio },
                artworkUrl = webUrl(first("image") ?: first("cover") ?: first("thumb")),
                duration = first("duration")?.let(::seconds),
                wavlakeId = if (isWavlake) d.lowercase() else null,
                isPreview = preview,
                pageUrl = if (preview) fullSongPage(first("alt")) else null,
                hashtags = tags.filter { it.size >= 2 && it[0] == "t" }.map { it[1].trim().lowercase().removePrefix("#") }
                    .filter { it.isNotEmpty() }.distinct(),
                trackNumber = position(first("track_number")), discNumber = position(first("disc_number")),
                deleted = tags.any { it.firstOrNull() == "deleted" },
                zapSplits = com.nostrvault.data.audio.ZapSplits.parse(tags),
                zapTags = tags.filter { it.firstOrNull() == "zap" },
            )
        }

        /** A track or disc number from "3" or "3/12", else null. */
        fun position(raw: String?): Int? =
            raw?.trim()?.substringBefore('/')?.trim()?.toIntOrNull()?.takeIf { it > 0 }

        /** Seconds from a `duration` tag: "178", "84.5", or milliseconds ("179775", seen on 31337). */
        fun seconds(raw: String): Int? {
            val value = raw.trim().toDoubleOrNull()?.takeIf { it.isFinite() && it > 0 } ?: return null
            val secs = if (value > 36_000) value / 1000 else value
            return if (secs >= 1) Math.round(secs).toInt() else null
        }

        /**
         * The newest event for each address, minus soft-deleted ones, newest first. One author's album stays
         * together, in disc then track number order, where its newest song falls (songs without a track number keep
         * newest first). Web: nostr-music.js latestSongs.
         */
        fun latest(tracks: List<NostrTrack>): List<NostrTrack> {
            val newest = tracks.groupBy { it.address }
                .map { (_, versions) -> versions.maxWith(compareBy<NostrTrack> { it.createdAt }.thenByDescending { it.eventId }) }
                .filter { !it.deleted }
                .sortedWith(compareByDescending<NostrTrack> { it.createdAt }.thenBy { it.eventId })
            fun albumKey(t: NostrTrack): String? =
                if (t.album != null && t.trackNumber != null) "${t.pubkey}|${t.album.trim().lowercase()}" else null
            val albums = LinkedHashMap<String, MutableList<NostrTrack>>()
            for (t in newest) albumKey(t)?.let { albums.getOrPut(it) { mutableListOf() }.add(t) }
            val out = ArrayList<NostrTrack>(newest.size)
            for (t in newest) {
                val key = albumKey(t)
                if (key == null) { out.add(t); continue }
                val group = albums.remove(key) ?: continue
                // sortedWith is stable, so equal disc+track keep newest-first order.
                out.addAll(group.sortedWith(compareBy<NostrTrack>({ it.discNumber ?: 1 }, { it.trackNumber })))
            }
            return out
        }

        /**
         * Hidden by the mute list: a muted word in its title, artist or album, a muted hashtag, or its event id as
         * a muted thread. iOS: the WebGate subject in NostrMusicSource.
         */
        fun isMuted(track: NostrTrack, mutes: com.nostrvault.data.model.MuteRules): Boolean =
            !mutes.isEmpty && mutes.hides(
                id = track.eventId,
                content = listOfNotNull(track.title, track.artist, track.album).joinToString(" "),
                tags = track.hashtags.map { listOf("t", it) },
            )

        /** Drops the songs Wavlake's own catalog already shows (by track id). */
        fun removingWavlake(tracks: List<NostrTrack>, ids: Set<String>): List<NostrTrack> {
            if (ids.isEmpty()) return tracks
            val lowered = ids.map { it.lowercase() }.toSet()
            return tracks.filter { t -> t.wavlakeId?.let { it !in lowered } ?: true }
        }

        private fun hostOf(url: String): String? = runCatching { URI(url).host?.lowercase() }.getOrNull()

        private fun webUrl(raw: String?): String? {
            val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase()
            return if ((scheme == "https" || scheme == "http") && !uri.host.isNullOrEmpty()) trimmed else null
        }

        private fun isAudioPath(raw: String): Boolean {
            val path = runCatching { URI(raw).path }.getOrNull().orEmpty()
            return path.substringAfterLast('.', "").lowercase() in AUDIO_EXT
        }

        private fun imetaFields(tag: List<String>): Map<String, String> {
            val fields = LinkedHashMap<String, String>()
            for (part in tag.drop(1)) {
                val space = part.indexOf(' ')
                if (space <= 0) continue
                fields.putIfAbsent(part.substring(0, space), part.substring(space + 1))
            }
            return fields
        }

        /** Wavlake's `alt` ends "Full song: https://wavlake.com/track/…". */
        private fun fullSongPage(alt: String?): String? {
            val start = alt?.indexOf("https://")?.takeIf { it >= 0 } ?: return null
            return webUrl(alt.substring(start).split(Regex("\\s+")).first())
        }
    }
}

/**
 * Which relays the Music tab asks for whose songs (Logen 2026-12-01: each author's own relays). A listed author is
 * asked only on relays in their NIP-65 list: your read relays that the list names, else the outbox relays
 * [com.nostrvault.service.FeedOutboxPlan] picks to cover them. An author with no list yet, or only down relays, is
 * asked on your read relays. Every author is also asked on [ownRelays] (the recommended relays plus yours):
 * the app publishes songs there, so a song whose author's NIP-65 list is stale still shows (Music tab check
 * 2026-12-07: BTCforPlebs's list named only localhost + nos.lol, the song sat on primal + relay.btcforplebs).
 * iOS: NostrMusicRelayPlan.
 */
object NostrMusicRelayPlan {
    /** Where the app writes songs: the recommended relays, then the account's own write relays. */
    fun ownRelays(accountWriteRelays: List<String>): List<String> =
        (com.nostrvault.relay.RelayConfiguration.FALLBACK_RELAYS + accountWriteRelays)
            .distinctBy { com.nostrvault.service.FeedOutboxPlan.normalizedKey(it) ?: it }

    fun plan(
        authors: Collection<String>,
        writeRelays: Map<String, List<String>>,
        readRelays: List<String>,
        unreachableRelays: Collection<String> = emptyList(),
        ownRelays: List<String> = emptyList(),
    ): Map<String, List<String>> {
        val key = com.nostrvault.service.FeedOutboxPlan::normalizedKey
        val down = unreachableRelays.mapNotNull(key).toSet()
        val reads = readRelays.filter { raw -> key(raw)?.let { it !in down } ?: false }
        val result = HashMap<String, MutableSet<String>>()
        for (author in authors.toSet()) {
            val listed = (writeRelays[author] ?: emptyList()).mapNotNull(key).toSet() - down
            if (listed.isEmpty()) {
                reads.forEach { result.getOrPut(it) { mutableSetOf() }.add(author) }
                continue
            }
            reads.filter { key(it) in listed }.forEach { result.getOrPut(it) { mutableSetOf() }.add(author) }
        }
        val extras = com.nostrvault.service.FeedOutboxPlan.plan(
            follows = authors, writeRelays = writeRelays, feedRelays = reads, unreachableRelays = unreachableRelays,
        )
        extras.forEach { (relay, picked) -> result.getOrPut(relay) { mutableSetOf() }.addAll(picked) }
        // One entry per relay: an own relay already in the plan under another spelling joins that entry.
        val byKey = result.keys.associateBy { key(it) }
        for (raw in ownRelays) {
            val k = key(raw) ?: continue
            if (k in down) continue
            result.getOrPut(byKey[k] ?: raw) { mutableSetOf() }.addAll(authors)
        }
        return result.filterValues { it.isNotEmpty() }.mapValues { it.value.sorted() }
    }
}
