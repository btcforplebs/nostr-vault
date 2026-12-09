package com.nostrvault.data.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Date

/** Classic: archived 2013-17 Vines on diVine's relay, and the filters that ask for them. */
class ClassicVineTest {

    // Tags as relay.divine.video serves them (Dom Hofmann's farewell Vine, 2026-12-09).
    private val vineTags = listOf(
        listOf("d", "5LZ13F0OM3n"),
        listOf("imeta", "url https://media.divine.video/b97e", "m video/mp4", "image https://media.divine.video/b97e.jpg", "dim 480x480"),
        listOf("title", "Farewell, Vine."),
        listOf("loops", "13004"),
        listOf("author", "Dom Hofmann"),
        listOf("vine_id", "5LZ13F0OM3n"),
        listOf("platform", "vine"),
        listOf("r", "https://vine.co/v/5LZ13F0OM3n"),
        listOf("L", "archive.divine.video"),
        listOf("l", "vine-archive", "archive.divine.video"),
    )

    private fun note(tags: List<List<String>>, createdAt: Long) = FeedNote(
        id = "v1", pubkey = "archive", content = "Farewell, Vine.\n\nOriginal stats: 13004 loops - 0 likes",
        createdAt = Date(createdAt * 1000), tags = tags, kind = 34236,
        repostedBy = null, isReply = false, replyToPubkey = null, parentEventId = null,
        mediaURLs = emptyList(), linkURLs = emptyList(), quotedEventIds = emptyList(), repostedEventId = null,
    )

    @Test
    fun `archived vine reads author, loops, year and link`() {
        val vine = ClassicVine.from(vineTags, 1_484_679_750L)!!
        assertEquals("Dom Hofmann", vine.author)
        assertEquals(13004L, vine.loops)
        assertEquals(2017, vine.year)
        assertEquals("https://vine.co/v/5LZ13F0OM3n", vine.vineUrl)
    }

    @Test
    fun `a diVine video of today is not classic`() {
        val modern = listOf(listOf("d", "x"), listOf("title", "Cat cuddles"), listOf("imeta", "url https://media.divine.video/f6ea", "m video/mp4"))
        assertFalse(ClassicVine.isClassic(modern))
        assertNull(ClassicVine.from(modern, 1_796_745_947L))
    }

    @Test
    fun `either the label or the platform tag marks a vine`() {
        assertTrue(ClassicVine.isClassic(listOf(listOf("platform", "vine"))))
        assertTrue(ClassicVine.isClassic(listOf(listOf("l", "vine-archive", "archive.divine.video"))))
        assertFalse(ClassicVine.isClassic(listOf(listOf("platform", "tiktok"))))
    }

    @Test
    fun `missing or junk loops stay unknown`() {
        assertNull(ClassicVine.from(listOf(listOf("platform", "vine"), listOf("loops", "lots")), 1_400_000_000L)!!.loops)
        assertNull(ClassicVine.from(listOf(listOf("platform", "vine")), 1_400_000_000L)!!.author)
    }

    @Test
    fun `reel carries the vine details`() {
        val reel = Reel.from(note(vineTags, 1_484_679_750L), 1_484_679_750L)
        assertNotNull(reel)
        assertEquals("Dom Hofmann", reel!!.classic?.author)
        assertEquals("https://media.divine.video/b97e", reel.videoUrl)
        assertEquals("Farewell, Vine.", reel.title)
    }

    @Test
    fun `loops label reads short`() {
        assertEquals("1 loop", ClassicVine.loopsLabel(1))
        assertEquals("9,999 loops", ClassicVine.loopsLabel(9_999))
        assertEquals("13K loops", ClassicVine.loopsLabel(13_004))
        assertEquals("1.2M loops", ClassicVine.loopsLabel(1_234_567))
        assertEquals("2B loops", ClassicVine.loopsLabel(2_000_000_000))
    }

    @Test
    fun `classic browse starts at 2017-01-18 with no authors`() {
        assertEquals(
            listOf("""{"kinds":[34236],"limit":100,"until":1484697600}"""),
            ReelCursors().filters(authors = null, startBefore = ClassicVine.BROWSE_BEFORE),
        )
    }

    @Test
    fun `classic search first page still starts before 2018`() {
        assertEquals(
            listOf("""{"kinds":[34236],"limit":100,"until":1514764800,"search":"cat"}"""),
            ReelCursors().filters(authors = null, startBefore = ClassicVine.BEFORE, search = "cat"),
        )
    }

    @Test
    fun `classic search adds an escaped NIP-50 search and pages with until`() {
        val next = ReelCursors().afterPage(listOf(mapOf(ReelStream.VIDEO to 1_400_000_000L)), producedReels = true)
        assertEquals(
            listOf("""{"kinds":[34236],"limit":100,"until":1399999999,"search":"cat \"dance\""}"""),
            next.filters(authors = null, startBefore = ClassicVine.BEFORE, search = "  cat \"dance\" "),
        )
    }

    @Test
    fun `blank search is left out`() {
        ReelCursors().filters(authors = null, startBefore = ClassicVine.BEFORE, search = "  ")
            .forEach { assertFalse(it.contains("search")) }
    }
}
