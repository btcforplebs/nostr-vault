package com.nostrvault.data.local

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * A profile opened before shows its first page from disk after an app
 * restart. Before, every profile started from an empty list after a restart.
 */
class ProfilePageCacheTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun pk(c: Char) = c.toString().repeat(64)
    private fun note(i: Int, author: String) = FeedNote.fromEvent(
        id = "%064x".format(i), pubkey = author, content = "note $i", tags = emptyList(),
        createdAt = 1_700_000_000L + i, kind = 1, verify = { true },
    )

    @Test fun restartShowsTheLastVisitsNotes() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        ProfilePageCache({ dir }).save(a, (1..30).map { note(it, a) })
        // A new instance stands in for the next app launch.
        val loaded = ProfilePageCache({ dir }).load(a)
        assertEquals(ProfilePageCache.NOTES_EACH, loaded.size)
        assertEquals("note 30", loaded.first().content)
        assertEquals(java.util.Date(1_700_000_030_000L), loaded.first().createdAt)
    }

    @Test fun keepsOnlyTheirOwnNotes() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        ProfilePageCache({ dir }).save(a, listOf(note(1, a), note(2, pk('b'))))
        assertEquals(listOf("note 1"), ProfilePageCache({ dir }).load(a).map { it.content })
    }

    @Test fun oldestTouchedProfileGoesFirst() {
        val dir = tmp.newFolder("pages")
        val cache = ProfilePageCache({ dir }, maxProfiles = 2)
        val (a, b, c) = listOf(pk('a'), pk('b'), pk('c'))
        cache.save(a, listOf(note(1, a))); File(dir, "$a.json").setLastModified(1_000)
        cache.save(b, listOf(note(2, b))); File(dir, "$b.json").setLastModified(2_000)
        cache.save(c, listOf(note(3, c)))
        assertFalse(File(dir, "$a.json").exists())
        assertTrue(cache.load(b).isNotEmpty())
        assertTrue(cache.load(c).isNotEmpty())
    }

    @Test fun unreadableOrMissingIsEmpty() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        File(dir, "$a.json").writeText("{not json")
        assertTrue(ProfilePageCache({ dir }).load(a).isEmpty())
        assertTrue(ProfilePageCache({ null }).load(a).isEmpty())
        assertTrue(ProfilePageCache({ dir }).load("../etc").isEmpty())
    }
}
