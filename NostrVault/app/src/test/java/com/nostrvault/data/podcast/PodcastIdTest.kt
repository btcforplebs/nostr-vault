package com.nostrvault.data.podcast

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Twin of MediaLogicTests/PodcastIDTests.swift. */
class PodcastIdTest {
    /** The two pairs the podcast namespace's guid.md gives. */
    @Test
    fun feedGuidMatchesTheSpecExamples() {
        assertEquals("917393e3-1b1e-5cef-ace4-edaa54e1f810", PodcastId.feedGuid("mp3s.nashownotes.com/pc20rss.xml"))
        assertEquals("9b024349-ccf0-5f69-a609-6b82873eab3c", PodcastId.feedGuid("podnews.net/rss"))
    }

    @Test
    fun feedGuidStripsSchemeAndTrailingSlashes() {
        val g = "9b024349-ccf0-5f69-a609-6b82873eab3c"
        assertEquals(g, PodcastId.feedGuid("https://podnews.net/rss"))
        assertEquals(g, PodcastId.feedGuid("http://podnews.net/rss//"))
        assertEquals(g, PodcastId.feedGuid(" https://podnews.net/rss/ \n"))
    }

    @Test
    fun tagsAndRootTags() {
        val ep = PodcastId.Episode("https://bowlafterbowl.com/episodes/episode-468/")
        assertEquals(
            listOf(
                listOf("i", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/", "https://fountain.fm/episode/x"),
                listOf("k", "podcast:item:guid"),
            ),
            ep.tags(hint = "https://fountain.fm/episode/x"),
        )
        assertEquals(
            listOf(
                listOf("I", "podcast:item:guid:https://bowlafterbowl.com/episodes/episode-468/"),
                listOf("K", "podcast:item:guid"),
            ),
            ep.rootTags(),
        )
        assertEquals(listOf(listOf("i", "podcast:guid:abc"), listOf("k", "podcast:guid")), PodcastId.Show("abc").tags())
        assertEquals("podcast:publisher:guid", PodcastId.Publisher("p").kind)
    }

    @Test
    fun parsesEachPrefixAndRejectsEmptyOrForeign() {
        assertEquals(PodcastId.Show("abc"), PodcastId.fromValue("podcast:guid:abc"))
        assertEquals(PodcastId.Episode("abc"), PodcastId.fromValue("podcast:item:guid:abc"))
        assertEquals(PodcastId.Publisher("abc"), PodcastId.fromValue("podcast:publisher:guid:abc"))
        assertNull(PodcastId.fromValue("podcast:item:guid:"))
        assertNull(PodcastId.fromValue("isbn:9780765382030"))
        // Exact compare: case and slashes are part of the GUID.
        assertNotEquals(PodcastId.fromValue("podcast:item:guid:ABC"), PodcastId.fromValue("podcast:item:guid:abc"))
    }

    /** A Fountain kind-1 note: episode + show `i` tags, a repeat, junk. */
    @Test
    fun allInTagsKeepsOrderHintsAndDropsRepeats() {
        val tags = listOf(
            listOf("i", "podcast:item:guid:e1", "https://fountain.fm/episode/E"),
            listOf("k", "podcast:item:guid"),
            listOf("i", "podcast:guid:s1", ""),
            listOf("i", "podcast:item:guid:e1"),
            listOf("I", "podcast:item:guid:root"),
            listOf("i"),
            listOf("i", "https://example.com"),
        )
        val all = PodcastId.allInTags(tags)
        assertEquals(listOf(PodcastId.Episode("e1"), PodcastId.Show("s1")), all.map { it.first })
        assertEquals(listOf("https://fountain.fm/episode/E", null), all.map { it.second })
    }
}
