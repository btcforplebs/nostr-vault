package com.nostrvault.ui.screens.groups

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.relay.HavenQuoteDecoder
import com.nostrvault.service.NostrService
import com.nostrvault.service.audio.NostrMusicFetch
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.service.audio.PublishedSongs
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.service.groups.RoomMusicChoice
import com.nostrvault.ui.screens.BlossomPickerMedia
import com.nostrvault.ui.screens.audio.NostrMusicViewModel
import com.nostrvault.ui.screens.audio.NostrSongShare
import com.nostrvault.ui.screens.blossomShareLink
import com.nostrvault.ui.screens.BlossomMediaItem
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import javax.inject.Inject

/**
 * Room music's picker and now-playing row (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md): your own Nostr songs (36787 /
 * 31337 you posted) and the audio files in your Vault, and the song behind someone's `nv.nowplaying` link. Apple
 * twin: RoomMusicPicker / RoomNowPlayingRow; web: RoomMusic.jsx.
 */
@HiltViewModel
class RoomMusicViewModel @Inject constructor(
    val voice: GroupVoiceService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val pickerMedia: BlossomPickerMedia,
) : ViewModel() {
    private val _songs = MutableStateFlow<List<NostrTrack>>(emptyList())
    val songs: StateFlow<List<NostrTrack>> = _songs.asStateFlow()
    private val _files = MutableStateFlow<List<BlossomMediaItem>>(emptyList())
    val files: StateFlow<List<BlossomMediaItem>> = _files.asStateFlow()
    private val _loading = MutableStateFlow(false)
    val loading: StateFlow<Boolean> = _loading.asStateFlow()
    /** Songs behind now-playing links, by link; null while (or after failing at) looking. */
    private val _resolved = MutableStateFlow<Map<String, NostrTrack?>>(emptyMap())
    val resolved: StateFlow<Map<String, NostrTrack?>> = _resolved.asStateFlow()
    val profiles = nostrService.profiles

    /** Loads the picker's lists: your songs and your Vault's audio files. */
    fun loadPicker() {
        if (_loading.value) return
        _loading.value = true
        val me = nostrService.activeHexPubkey
        viewModelScope.launch {
            val songs = runCatching { ownSongs(me) }.getOrDefault(emptyList())
            _songs.value = songs
            _files.value = runCatching { pickerMedia.load().filter { it.isAudio } }.getOrDefault(emptyList())
            _loading.value = false
        }
    }

    private suspend fun ownSongs(me: String): List<NostrTrack> {
        if (me.isEmpty()) return emptyList()
        val relays = withContext(Dispatchers.IO) {
            val own = runCatching { nostrService.ownListRelays(me) }.getOrDefault(emptyList())
            (own + configStore.config.value.writeRelays + configStore.config.value.readRelays + NostrMusicFetch.FALLBACK_RELAY)
                .map { it.trim() }.filter { it.startsWith("wss://") || it.startsWith("ws://") }.distinct().take(MAX_RELAYS)
        }
        val events = withContext(Dispatchers.IO) {
            nostrService.queryRawEvents(listOf(NostrMusicFetch.filter(NostrTrack.KINDS, listOf(me), 200)), relays, timeoutMs = 8_000L)
        }
        val parsed = withContext(Dispatchers.Default) { events.mapNotNull(NostrMusicViewModel::trackFrom) }
        val just = PublishedSongs.songs.value.filter { it.pubkey.equals(me, ignoreCase = true) }
        return NostrTrack.latest(PublishedSongs.merged(parsed.filter { it.pubkey.equals(me, ignoreCase = true) }, just))
    }

    /** Plays [song] into the room; its link is its naddr. */
    fun play(song: NostrTrack, artist: String?): Boolean {
        val naddr = NostrSongShare.naddr(song.address)?.let { "nostr:$it" }
        val title = listOfNotNull(song.title, artist).joinToString(" · ")
        return voice.playMusic(RoomMusicChoice(title, naddr, file = null, url = song.audioUrl))
    }

    /** Plays a Vault file into the room; its link is its public Blossom URL when it has one. */
    fun play(file: BlossomMediaItem): Boolean {
        val link = NowPlayingWire.valid(blossomShareLink(file), HavenQuoteDecoder)
        val title = NowPlayingWire.webTitle(file.localFile?.name ?: file.displayUrl)
        return voice.playMusic(RoomMusicChoice(title, link, file = file.localFile, url = file.displayUrl))
    }

    fun stop() = voice.stopMusic()

    /** Looks up the song behind a `nostr:naddr1…` link once. */
    fun resolve(link: String) {
        if (link in _resolved.value) return
        val c = (NowPlayingWire.parse(link, HavenQuoteDecoder) as? NowPlayingWire.Link.Song)?.coordinate ?: return
        _resolved.value = _resolved.value + (link to null)
        nostrService.fetchMissingProfiles(listOf(c.pubkey))
        viewModelScope.launch {
            val filter = """{"kinds":[${c.kind}],"authors":["${c.pubkey}"],"#d":[${kotlinx.serialization.json.JsonPrimitive(c.dTag)}],"limit":5}"""
            // The naddr carries no relay hints: the author's lists, ours, and the music relays songs live on.
            val relays = (nostrService.relayLists.value[c.pubkey].orEmpty() + nostrService.outboxRelays.value[c.pubkey].orEmpty() +
                MUSIC_RELAYS + configStore.config.value.readRelays + NostrService.PROFILE_RELAYS)
                .map { it.trim() }.filter { it.startsWith("wss://") }.distinct().take(MAX_RELAYS)
            val events = withContext(Dispatchers.IO) { runCatching { nostrService.queryRawEvents(listOf(filter), relays, 8_000L) }.getOrDefault(emptyList()) }
            val track = withContext(Dispatchers.Default) {
                NostrTrack.latest(events.mapNotNull(NostrMusicViewModel::trackFrom).filter { it.d == c.dTag && it.pubkey == c.pubkey.lowercase() })
                    .firstOrNull()
            }
            _resolved.value = _resolved.value + (link to track)
        }
    }

    /** "You", their profile name, or the start of their key. */
    fun who(pubkey: String, state: GroupVoiceService.State.InRoom): String {
        if (state.people.any { it.isMe && it.pubkey == pubkey }) return "You"
        return profiles.value[pubkey]?.bestName ?: (pubkey.take(8) + "…")
    }

    private companion object {
        const val MAX_RELAYS = 10
        /** Where most Nostr songs are: Wavlake's own relay, and the music fallback the Music tab uses. */
        val MUSIC_RELAYS = listOf("wss://relay.wavlake.com", NostrMusicFetch.FALLBACK_RELAY)
    }
}
