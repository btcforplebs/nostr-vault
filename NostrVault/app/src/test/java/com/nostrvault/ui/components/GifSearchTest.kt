package com.nostrvault.ui.components

import com.nostrvault.data.gif.NostrBuildGif
import com.nostrvault.data.gif.NostrBuildGifs
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The GIF picker shows what was searched: more of the same words, and the newest search wins. */
class GifSearchTest {
    private val asked = mutableListOf<Pair<String, Int>>()
    private fun gifs(words: String, page: Int, n: Int = NostrBuildGifs.PAGE_SIZE) =
        List(n) { NostrBuildGif("$words-$page-$it", "u", "t", "p", null, 1f) }
    private fun search(fetch: suspend (String, Int) -> List<NostrBuildGif>) =
        GifSearch(CoroutineScope(Dispatchers.Unconfined)) { w, p -> asked += w to p; fetch(w, p) }

    @Test fun moreIsForTheWordsOnShowNotTheOnesBeingTyped() {
        val s = search { w, p -> gifs(w, p) }
        s.search(" cat ")
        s.showMore() // "dog" typed in the field, not searched
        assertEquals(listOf("cat" to 0, "cat" to 1), asked)
        assertEquals(NostrBuildGifs.PAGE_SIZE * 2, s.gifs.size)
    }

    @Test fun aNewSearchReplacesOneStillLoading() {
        val slow = CompletableDeferred<Unit>()
        val s = search { w, p -> if (w == "cat") slow.await(); gifs(w, p) }
        s.search("cat")
        assertTrue(s.loading)
        s.search("dog")
        assertEquals("dog", s.searched)
        slow.complete(Unit)
        assertFalse(s.loading)
        assertTrue(s.gifs.all { it.id.startsWith("dog") })
        assertEquals(null, s.error)
    }

    @Test fun aFailureSaysSoAndTheNextSearchWorks() {
        var down = true
        val s = search { w, p -> if (down) throw java.io.IOException("offline") else gifs(w, p, n = 3) }
        s.search("cat")
        assertEquals("offline", s.error)
        down = false
        s.search("cat")
        assertEquals(null, s.error)
        assertEquals(3, s.gifs.size)
        assertFalse("a short page is the last", s.canShowMore)
    }
}
