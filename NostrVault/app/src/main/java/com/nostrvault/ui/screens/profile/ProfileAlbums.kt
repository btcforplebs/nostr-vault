package com.nostrvault.ui.screens.profile

import com.nostrvault.service.audio.NostrPlaylist
import com.nostrvault.service.audio.NostrTrack

/**
 * A profile's Albums/Playlists shelf in its Music tab (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 B): each of the
 * person's kind 34139s with its tracks in the list's order, taken from their own songs already loaded. Refs to anyone
 * else's songs and songs not loaded or gone are dropped; a list with none left is not shown. Pure, for tests.
 * Web: nostr-playlists.js profileShelf. iOS: NostrProfileShelf.swift.
 */
object ProfileAlbums {
    data class Album(val list: NostrPlaylist, val tracks: List<NostrTrack>)

    /** [label] is "Albums" when every list holds only their own songs (Sunami posts albums as playlists), else "Playlists". */
    data class Shelf(val label: String, val albums: List<Album>)

    fun shelf(lists: List<NostrPlaylist>, songs: List<NostrTrack>, pubkey: String): Shelf {
        val owner = pubkey.lowercase()
        val have = songs.associateBy { it.address }
        fun own(ref: String) = ref.split(":", limit = 3).getOrNull(1) == owner
        val albums = NostrPlaylist.latest(lists).filter { it.pubkey == owner }
            .map { list -> Album(list, list.refs.filter(::own).mapNotNull { have[it] }) }
            .filter { it.tracks.isNotEmpty() }
        val allOwn = albums.all { a -> a.list.refs.all(::own) }
        return Shelf(if (allOwn) "Albums" else "Playlists", albums)
    }

    fun songCount(n: Int): String = if (n == 1) "1 song" else "$n songs"
}
