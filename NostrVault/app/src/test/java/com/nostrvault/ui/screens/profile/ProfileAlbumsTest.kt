package com.nostrvault.ui.screens.profile

import com.nostrvault.service.audio.NostrPlaylist
import com.nostrvault.service.audio.NostrTrack
import com.nostrvault.ui.screens.profile.ProfileSection.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The profile Music tab's Albums/Playlists shelf and Music pinned on the row (NV_PROFILE_MUSIC §4 A+B); twin of web #3169, iOS #3342. */
class ProfileAlbumsTest {
    private val me = "a".repeat(64)
    private val other = "b".repeat(64)

    private fun song(d: String, by: String = me): NostrTrack =
        NostrTrack.parse(36787, d, by, 1, listOf(listOf("d", d), listOf("title", d), listOf("url", "https://e.com/$d.mp3")))!!

    private fun list(d: String, refs: List<String>, by: String = me, created: Long = 10): NostrPlaylist =
        NostrPlaylist.parse(34139, d + created, by, created, listOf(listOf("d", d), listOf("title", d.uppercase())) + refs.map { listOf("a", it) })!!

    private fun ref(d: String, by: String = me) = "36787:$by:$d"

    @Test fun albumsKeepListOrderAndDropMissingSongs() {
        val shelf = ProfileAlbums.shelf(listOf(list("album", listOf(ref("three"), ref("gone"), ref("one")))),
            listOf(song("one"), song("two"), song("three")), me)
        assertEquals("Albums", shelf.label)
        assertEquals(listOf("three", "one"), shelf.albums.single().tracks.map { it.d })
    }

    @Test fun albumNumbersAreListPlacesWithGapsLikeApple() {
        val album = ProfileAlbums.shelf(listOf(list("album", listOf(ref("three"), ref("gone"), ref("one")))),
            listOf(song("one"), song("three")), me).albums.single()
        assertTrue(album.isAlbum)
        assertEquals(listOf(1, 3), album.numbers)
        val mix = ProfileAlbums.shelf(listOf(list("mix", listOf(ref("one"), ref("theirs", other)))),
            listOf(song("one"), song("theirs", other)), me).albums.single()
        assertFalse(mix.isAlbum)
    }

    @Test fun someoneElsesSongMakesItPlaylistsAndIsDropped() {
        val shelf = ProfileAlbums.shelf(listOf(list("mix", listOf(ref("one"), ref("theirs", other)))),
            listOf(song("one"), song("theirs", other)), me)
        assertEquals("Playlists", shelf.label)
        assertEquals(listOf("one"), shelf.albums.single().tracks.map { it.d })
    }

    @Test fun emptyListsAndOtherAuthorsListsAreHidden() {
        val songs = listOf(song("one"))
        val shelf = ProfileAlbums.shelf(listOf(list("empty", listOf(ref("gone"))), list("theirs", listOf(ref("one")), other),
            list("keep", listOf(ref("one")))), songs, me)
        assertEquals(listOf("keep"), shelf.albums.map { it.list.d })
        assertTrue(ProfileAlbums.shelf(listOf(list("empty", listOf(ref("gone")))), songs, me).albums.isEmpty())
    }

    @Test fun newestVersionWins() {
        val shelf = ProfileAlbums.shelf(listOf(list("album", listOf(ref("two"), ref("one")), created = 20), list("album", listOf(ref("one")))),
            listOf(song("one"), song("two")), me.uppercase())
        assertEquals(listOf("two", "one"), shelf.albums.single().tracks.map { it.d })
    }

    @Test fun songCount() {
        assertEquals("1 song", ProfileAlbums.songCount(1))
        assertEquals("4 songs", ProfileAlbums.songCount(4))
    }

    @Test fun extrasAskForTheirPlaylists() {
        assertTrue(ProfileExtras.filters(me).any { it.contains("\"kinds\":[34139]") && it.contains(me) })
    }

    private val base = listOf(NOTES, MEDIA, REPLIES, REPOSTS, TAGGED)

    @Test fun musicPinnedThirdInFrontOfReplies() {
        val slots = ProfileTabSlots.of(ProfileLateTabs.visible(setOf(MUSIC), shopAlwaysVisible = false))
        assertEquals(listOf(NOTES, MEDIA, MUSIC), slots.tabs)
        assertEquals(listOf(REPLIES, REPOSTS, TAGGED), slots.more)
        val full = ProfileTabSlots.of(ProfileLateTabs.visible(setOf(MUSIC, ARTICLES), shopAlwaysVisible = true))
        assertEquals(listOf(NOTES, MEDIA, MUSIC), full.tabs)
        assertEquals(listOf(REPLIES, REPOSTS, TAGGED, ARTICLES, SHOP), full.more)
    }

    @Test fun noMusicKeepsTodaysRow() {
        val slots = ProfileTabSlots.of(base + ARTICLES)
        assertEquals(listOf(NOTES, MEDIA, REPLIES), slots.tabs)
        assertFalse(MUSIC in slots.more)
    }
}
