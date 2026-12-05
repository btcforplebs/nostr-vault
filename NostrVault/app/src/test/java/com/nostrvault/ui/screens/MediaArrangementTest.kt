package com.nostrvault.ui.screens

import org.junit.Assert.assertEquals
import org.junit.Test

/** V-D14: the off-main arrangement is the same filter, sort and sections the screen built in composition. */
class MediaArrangementTest {
    @Test fun `arrange is the type filter, then the sort, then the date sections`() {
        val day = 86_400L
        val now = System.currentTimeMillis() / 1000
        val mimes = listOf("image/jpeg", "video/mp4", "image/gif", "audio/mpeg", "application/pdf", null)
        val items = (0 until 40).map { i ->
            BlossomMediaItem(
                sha256 = i.toString(16).padStart(64, '0'),
                displayUrl = "https://b.example/$i",
                localFile = null,
                mimeType = mimes[i % mimes.size],
                size = (i * 7919L) % 100_000,
                uploaded = if (i % 5 == 0) null else now - (i * 37 % 90) * day,
                lastModified = null,
                isLocal = i % 2 == 0,
                postedAt = if (i % 3 == 0) now - i * day else null,
            )
        }
        for (sort in MediaSortOption.values()) {
            for (selection in listOf(MediaTypeSelection.ALL, setOf(MediaTypeFilter.PHOTO), setOf(MediaTypeFilter.VIDEO, MediaTypeFilter.GIF), emptySet())) {
                val want = sort.sorted(items.filter { MediaTypeSelection.matches(selection, it) })
                val got = MediaArrangements.arrange(items, selection, sort)
                assertEquals("$sort $selection items", want, got.items)
                assertEquals("$sort $selection sections", MediaDateGrouping.sections(want, sort), got.sections)
            }
        }
    }
}
