package com.nostrvault.ui.components

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Feed rows show a huge note's first 3,000 characters (crash review A3/A4, iOS #3847). */
class HugeNoteClampTest {
    @Test fun shortTextIsLeftAlone() {
        val text = "hello #nostr"
        assertEquals(HugeNoteClamp.Clamped(text, false), HugeNoteClamp.clamp(text))
    }

    @Test fun textAtTheLimitIsLeftAlone() {
        val text = "a".repeat(HugeNoteClamp.MAX_CHARACTERS)
        assertFalse(HugeNoteClamp.clamp(text).clamped)
    }

    @Test fun longTextIsCutAtAWordWithAnEllipsis() {
        val text = "word ".repeat(2_000)
        val out = HugeNoteClamp.clamp(text)
        assertTrue(out.clamped)
        assertTrue(out.text.endsWith("word…"))
        assertTrue(out.text.length <= HugeNoteClamp.MAX_CHARACTERS + 1)
    }

    @Test fun oneHugeWordIsCutAsIs() {
        val out = HugeNoteClamp.clamp("x".repeat(10_000))
        assertEquals("x".repeat(HugeNoteClamp.MAX_CHARACTERS) + "…", out.text)
    }

    @Test fun neverSplitsASurrogatePair() {
        val text = "a".repeat(HugeNoteClamp.MAX_CHARACTERS - 1) + "😀".repeat(10)
        val out = HugeNoteClamp.clamp(text).text.removeSuffix("…")
        assertFalse(Character.isHighSurrogate(out.last()))
    }

    @Test fun aURLBeforeTheCutIsNotSplit() {
        val url = "https://example.com/" + "p".repeat(40)
        val text = "a ".repeat(1_480) + url + " tail ".repeat(500)
        val out = HugeNoteClamp.clamp(text).text
        assertFalse(out.contains("https://example.com/p") && !out.contains(url))
    }

    @Test fun manyHashtagsParseFastAndKeepEveryTag() {
        // 64 KB of "#a " was ~2x10^8 overlap checks before the linear check.
        val text = "#a ".repeat(21_000)
        val start = System.nanoTime()
        val segments = parseContentSegments(text, emptySet())
        val ms = (System.nanoTime() - start) / 1_000_000
        assertEquals(21_000, segments.count { it is ContentSegment.Hashtag })
        assertTrue("parse took $ms ms", ms < 2_000)
    }

    @Test fun overlapRulesUnchanged() {
        // A URL's #fragment is not a hashtag; a hashtag after it still is.
        val segments = parseContentSegments("see https://x.com/page#top and #nostr", emptySet())
        assertEquals(listOf("nostr"), segments.filterIsInstance<ContentSegment.Hashtag>().map { it.tag })
        assertEquals(1, segments.count { it is ContentSegment.Url })
    }
}
