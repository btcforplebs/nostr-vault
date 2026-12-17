package com.nostrvault.ui.screens.feed

import com.nostrvault.data.model.FeedNote
import org.junit.Assert.assertEquals
import org.junit.Test

/** iOS #3847: a note warms at most 10 media URLs. */
class FeedPrefetchCapTest {
    @Test fun atMostTenMediaPerNote() {
        val content = (1..25).joinToString(" ") { "https://img.example.com/$it.jpg" }
        val note = FeedNote.fromEvent("a".repeat(64), "b".repeat(64), content, emptyList(), 1_000, 1)
        assertEquals(25, note.mediaURLs.size)
        val items = prefetchItemsFor(note, emptyMap())
        assertEquals(MAX_PREFETCH_MEDIA, items.size)
    }
}
