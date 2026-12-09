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
    private val me = pk('f')
    private fun note(i: Int, author: String) = FeedNote.fromEvent(
        id = "%064x".format(i), pubkey = author, content = "note $i", tags = emptyList(),
        createdAt = 1_700_000_000L + i, kind = 1, verify = { true },
    )

    @Test fun restartShowsTheLastVisitsNotes() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        ProfilePageCache({ dir }).save(me, a, (1..30).map { note(it, a) })
        // A new instance stands in for the next app launch.
        val loaded = ProfilePageCache({ dir }).load(me, a)
        assertEquals(ProfilePageCache.NOTES_EACH, loaded.size)
        assertEquals("note 30", loaded.first().content)
        assertEquals(java.util.Date(1_700_000_030_000L), loaded.first().createdAt)
    }

    @Test fun keepsOnlyTheirOwnNotes() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        ProfilePageCache({ dir }).save(me, a, listOf(note(1, a), note(2, pk('b'))))
        assertEquals(listOf("note 1"), ProfilePageCache({ dir }).load(me, a).map { it.content })
    }

    @Test fun oldestTouchedProfileGoesFirst() {
        val dir = tmp.newFolder("pages")
        val cache = ProfilePageCache({ dir }, maxProfiles = 2)
        val (a, b, c) = listOf(pk('a'), pk('b'), pk('c'))
        cache.save(me, a, listOf(note(1, a))); File(dir, "$me/$a.json").setLastModified(1_000)
        cache.save(me, b, listOf(note(2, b))); File(dir, "$me/$b.json").setLastModified(2_000)
        cache.save(me, c, listOf(note(3, c)))
        assertFalse(File(dir, "$me/$a.json").exists())
        assertTrue(cache.load(me, b).isNotEmpty())
        assertTrue(cache.load(me, c).isNotEmpty())
    }

    @Test fun unreadableOrMissingIsEmpty() {
        val dir = tmp.newFolder("pages")
        val a = pk('a')
        File(dir, me).mkdirs()
        File(dir, "$me/$a.json").writeText("{not json")
        assertTrue(ProfilePageCache({ dir }).load(me, a).isEmpty())
        assertTrue(ProfilePageCache({ null }).load(me, a).isEmpty())
        assertTrue(ProfilePageCache({ dir }).load(me, "../etc").isEmpty())
    }

    @Test fun eachAccountKeepsItsOwnAndRemovingOneDeletesIt() {
        val dir = tmp.newFolder("pages")
        val (a, other) = pk('a') to pk('e')
        val cache = ProfilePageCache({ dir })
        cache.save(me, a, listOf(note(1, a)))
        assertTrue("another account never sees what this one opened", cache.load(other, a).isEmpty())
        File(dir, "$a.json").writeText("[]")  // a file from before accounts had their own folder
        cache.forget(me)
        assertTrue(cache.load(me, a).isEmpty())
        assertFalse(File(dir, me).exists())
        assertFalse(File(dir, "$a.json").exists())
    }
}
