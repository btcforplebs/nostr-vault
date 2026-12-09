package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.Reel
import com.nostrvault.data.music.WavlakeTrack
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.RelayConfiguration
import com.nostrvault.service.NostrService
import com.nostrvault.ui.screens.music.MusicFeedState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.longOrNull

/**
 * One person's articles (kind 30023) and diVines (kind 34236) from the relays
 * the profile reads plus diVine's own relay, and their music from Wavlake.
 * Port of iOS ProfileExtrasLoader (ProfileView.swift).
 *
 * Wavlake can only be matched to a key through an artist's own page, so music
 * is found among the artists in recent rankings and the ones you've played: a
 * musician nobody has played lately has no Music tab yet.
 */
class ProfileExtrasLoader(
    private val scope: CoroutineScope,
    private val nostrService: NostrService,
) {
    private val _articles = MutableStateFlow<List<FeedNote>>(emptyList())
    val articles: StateFlow<List<FeedNote>> = _articles.asStateFlow()

    private val _reels = MutableStateFlow<List<Reel>>(emptyList())
    val reels: StateFlow<List<Reel>> = _reels.asStateFlow()

    private val _tracks = MutableStateFlow<List<WavlakeTrack>>(emptyList())
    val tracks: StateFlow<List<WavlakeTrack>> = _tracks.asStateFlow()

    /** Songs this person posted on Nostr (36787 / 31337, Audio plan B3), minus ones Wavlake already shows. */
    private val _nostrTracks = MutableStateFlow<List<com.nostrvault.service.audio.NostrTrack>>(emptyList())
    val nostrTracks: StateFlow<List<com.nostrvault.service.audio.NostrTrack>> = _nostrTracks.asStateFlow()
    private var receivedSongs: List<com.nostrvault.service.audio.NostrTrack> = emptyList()

    /** Their playlists/albums (kind 34139), newest version of each, for the Music tab's shelf (ProfileAlbums). */
    private val _playlists = MutableStateFlow<List<com.nostrvault.service.audio.NostrPlaylist>>(emptyList())
    val playlists: StateFlow<List<com.nostrvault.service.audio.NostrPlaylist>> = _playlists.asStateFlow()

    @Volatile private var loadedPubkey: String? = null
    private val jobs = mutableListOf<Job>()

    /** The relays this load asked, and what they answered: an outbox read later folds into it. */
    private val asked = mutableSetOf<String>()
    private var held: List<FeedNote> = emptyList()
    private var loadToken = 0

    @Synchronized
    fun load(pubkey: String, relays: List<String>, force: Boolean = false) {
        if (pubkey.isEmpty() || (!force && loadedPubkey == pubkey)) return
        jobs.forEach { it.cancel() }
        jobs.clear()
        // A refresh of the same person keeps their tabs until new answers land.
        if (loadedPubkey != pubkey) {
            _articles.value = emptyList(); _reels.value = emptyList(); _tracks.value = emptyList()
            _nostrTracks.value = emptyList(); receivedSongs = emptyList(); _playlists.value = emptyList()
        }
        loadedPubkey = pubkey
        val token = ++loadToken
        held = emptyList()
        asked.clear()
        asked += relays
        jobs += scope.launch(Dispatchers.Default) { loadEvents(pubkey, relays, token) }
        jobs += scope.launch(Dispatchers.IO) { loadMusic(pubkey) }
    }

    /**
     * Their outbox, known only after [load] (no relay list cached for someone
     * you don't follow): the relays not asked yet are asked now and what they
     * hold folds into the tabs. Before this a profile read the outbox only if
     * it was cached when the profile opened, so Music and Articles often never
     * showed for people outside your follows (Tory's parity check 12-06).
     */
    @Synchronized
    fun addRelays(pubkey: String, relays: List<String>) {
        if (pubkey != loadedPubkey) return
        val fresh = ProfileExtras.unasked(asked, relays)
        if (fresh.isEmpty()) return
        asked += fresh
        android.util.Log.d("ProfileExtras", "outbox known late: asking ${fresh.size} more relays")
        val token = loadToken
        jobs += scope.launch(Dispatchers.Default) { loadEvents(pubkey, fresh, token) }
    }

    private suspend fun loadEvents(pubkey: String, relays: List<String>, token: Int) {
        val events = nostrService.queryRawEvents(
            filters = ProfileExtras.filters(pubkey),
            relayUrls = relays,
            timeoutMs = 8_000L,
        )
        if (loadedPubkey != pubkey) return
        // No answer at all is a failed fetch, not proof the tabs are empty.
        if (events.isEmpty() && (_articles.value.isNotEmpty() || _reels.value.isNotEmpty() || _nostrTracks.value.isNotEmpty())) return
        val notes = fold(token, events.mapNotNull { ev -> noteFrom(ev, pubkey) }) ?: return
        _articles.value = ProfileExtras.articles(notes)
        _reels.value = ProfileExtras.reels(notes)
        receivedSongs = notes.mapNotNull { n ->
            com.nostrvault.service.audio.NostrTrack.parse(n.kind, n.id, n.pubkey, n.createdAt.time / 1000, n.tags)
        }
        _playlists.value = com.nostrvault.service.audio.NostrPlaylist.latest(notes.mapNotNull { n ->
            com.nostrvault.service.audio.NostrPlaylist.parse(n.kind, n.id, n.pubkey, n.createdAt.time / 1000, n.tags, n.content)
        })
        publishSongs()
    }

    /** This load's answers so far plus [fresh], one per id; null when a newer load started. */
    @Synchronized
    private fun fold(token: Int, fresh: List<FeedNote>): List<FeedNote>? {
        if (token != loadToken) return null
        held = (held + fresh).distinctBy { it.id }
        return held
    }

    /** The newest version of each song, without the ones Wavlake's catalog shows here. */
    private fun publishSongs() {
        _nostrTracks.value = com.nostrvault.service.audio.NostrTrack.removingWavlake(
            com.nostrvault.service.audio.NostrTrack.latest(receivedSongs), _tracks.value.map { it.id.lowercase() }.toSet(),
        )
    }

    private fun noteFrom(ev: JsonObject, pubkey: String): FeedNote? {
        fun str(key: String) = (ev[key] as? JsonPrimitive)?.contentOrNull
        val id = str("id") ?: return null
        if (str("pubkey") != pubkey) return null
        val kind = str("kind")?.toIntOrNull() ?: return null
        val createdAt = (ev["created_at"] as? JsonPrimitive)?.longOrNull ?: return null
        val tags = (ev["tags"] as? JsonArray)?.map { tag ->
            (tag as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
        } ?: return null
        if (!HavenBridge.verifyEvent(ev.toString())) return null
        return FeedNote.fromEvent(id, pubkey, str("content").orEmpty(), tags, createdAt, kind)
    }

    private suspend fun loadMusic(pubkey: String) {
        val (artists, _) = runCatching {
            MusicFeedState.followedArtists(setOf(pubkey), nostrService::npubToHex)
        }.getOrNull() ?: return
        val artist = artists.firstOrNull() ?: return
        if (loadedPubkey != pubkey) return
        val page = MusicFeedState.artistPage(artist.id) ?: return
        if (loadedPubkey != pubkey) return
        _tracks.value = page.tracks
        publishSongs()
    }
}

/** Pure parts of [ProfileExtrasLoader], for tests. */
object ProfileExtras {
    const val ARTICLE_KIND = 30023

    fun filters(pubkey: String): List<String> = listOf(
        """{"kinds":[$ARTICLE_KIND],"authors":["$pubkey"],"limit":100}""",
        """{"kinds":[${Reel.VIDEO_KINDS.joinToString(",")}],"authors":["$pubkey"],"limit":100}""",
        // Songs they posted on Nostr (Audio plan B3).
        """{"kinds":[${com.nostrvault.service.audio.NostrTrack.KINDS.joinToString(",")}],"authors":["$pubkey"],"limit":200}""",
        // Their albums/playlists (kind 34139), for the Music tab's shelf (Logen 2026-12-06, NV_PROFILE_MUSIC §4 B).
        """{"kinds":[${com.nostrvault.service.audio.NostrPlaylist.KIND}],"authors":["$pubkey"],"limit":50}""",
    )

    /** The relays of [relays] not in [asked], trimmed, once each: an outbox known late reads only these. */
    fun unasked(asked: Set<String>, relays: List<String>): List<String> =
        relays.map { it.trim() }.filter { it.isNotEmpty() && it !in asked }.distinct()

    /** `kind:pubkey:d`, the address every version of one event shares. */
    private fun address(note: FeedNote): String =
        "${note.kind}:${note.pubkey}:" + (note.tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1) ?: "")

    /** Addressable: the newest version of each, newest first. */
    fun newestVersions(notes: List<FeedNote>): List<FeedNote> =
        notes.groupBy(::address)
            .map { (_, versions) -> versions.maxWith(compareBy<FeedNote> { it.createdAt }.thenBy { it.id }) }
            .sortedWith(compareByDescending<FeedNote> { it.createdAt }.thenByDescending { it.id })

    fun articles(notes: List<FeedNote>): List<FeedNote> =
        newestVersions(notes.filter { it.kind == ARTICLE_KIND })

    /** diVines that play, one per video file, newest first. */
    fun reels(notes: List<FeedNote>): List<Reel> =
        newestVersions(notes.filter { it.kind in Reel.VIDEO_KINDS })
            .mapNotNull { Reel.from(it, it.createdAt.time / 1000) }
            .distinctBy { it.videoUrl }
            .sortedWith(Reel.NEWEST_FIRST)

    /**
     * Where this person's articles and diVines are likely to be: your relay
     * when it is running, the feed relays, their outbox, and diVine's relay.
     */
    fun relays(ownRelay: String?, feedRelays: List<String>, outbox: List<String>): List<String> = buildList {
        ownRelay?.let { add(it) }
        addAll(feedRelays.ifEmpty { RelayConfiguration.FALLBACK_RELAYS }.take(3))
        addAll(outbox.take(3))
        add(Reel.DIVINE_RELAY)
    }.map { it.trim() }.filter { it.isNotEmpty() }.distinct()
}
