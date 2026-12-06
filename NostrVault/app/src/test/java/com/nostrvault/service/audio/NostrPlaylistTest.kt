package com.nostrvault.service.audio

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** gruuv fit item 4: kind 34139 playlists, from a live gruuv sample (2026-12-06). */
class NostrPlaylistTest {
    private val jay = "047b0a885758425006386e758ec56f67883abcab5b635f64038f0eb9b39615ae"
    private val other = "d15c057bb148a48307801e7e34ad4f360cba5fe5fd7a4f88a659c312e5c94eb6"
    private val queue = listOf(
        listOf("d", "playlist-yq11x"), listOf("title", "Queue 8/26/2026"), listOf("description", "Saved from play queue"),
        listOf("alt", "Playlist: Queue 8/26/2026"), listOf("t", "gruuv"),
        listOf("a", "36787:$jay:track-xyxsesfx7"), listOf("a", "36787:$jay:track-7o57nrcp7"),
        listOf("a", "36787:${other.uppercase()}:track-gzwxjsns3"), listOf("a", "36787:$jay:track-xyxsesfx7"),
        listOf("a", "30023:$jay:an-article"), listOf("a", "36787:nothex:x"),
    )
    private fun parse(tags: List<List<String>>, at: Long = 100, id: String = "p1") =
        NostrPlaylist.parse(34139, id, "735D", at, tags, content = "Saved from play queue")

    @Test
    fun gruuvPlaylist() {
        val p = parse(queue)!!
        assertEquals("Queue 8/26/2026", p.title)
        assertEquals("Saved from play queue", p.description)
        assertEquals("34139:735d:playlist-yq11x", p.address)
        assertEquals(
            listOf("36787:$jay:track-xyxsesfx7", "36787:$jay:track-7o57nrcp7", "36787:$other:track-gzwxjsns3"), p.refs,
        )
        assertNull(parse(queue.filter { it[0] != "title" }))
        assertNull(parse(queue.filter { it[0] != "a" }))
        assertNull(NostrPlaylist.parse(30004, "x", "a", 1, queue))
    }

    @Test
    fun deletedPlaylistIsGoneEvenWithAnOlderLiveCopy() {
        val live = parse(queue, at = 100, id = "a")!!
        val gone = parse(queue + listOf(listOf("deleted")), at = 200, id = "b")!!
        assertEquals(emptyList<NostrPlaylist>(), NostrPlaylist.latest(listOf(live, gone)))
        assertEquals(1, NostrPlaylist.latest(listOf(live)).size)
    }

    @Test
    fun songsInPlaylistOrderAndWhatIsMissing() {
        val p = parse(queue)!!
        fun song(pk: String, d: String) = NostrTrack.parse(36787, d, pk, 1, listOf(listOf("d", d), listOf("title", d), listOf("url", "https://e.com/$d.mp3")))!!
        val loaded = listOf(song(other, "track-gzwxjsns3"), song(jay, "track-xyxsesfx7"))
        assertEquals(listOf("track-xyxsesfx7", "track-gzwxjsns3"), NostrPlaylist.songs(p, loaded).map { it.d })
        assertEquals(mapOf(jay to listOf("track-7o57nrcp7")), NostrPlaylist.missing(p, loaded))
        assertTrue(NostrPlaylist.missing(p, loaded + song(jay, "track-7o57nrcp7")).isEmpty())
    }
}
