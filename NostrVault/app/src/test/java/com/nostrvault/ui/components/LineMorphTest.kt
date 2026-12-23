package com.nostrvault.ui.components

import androidx.compose.ui.geometry.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A line's parts travel from their place in the line to their place in the post. */
class LineMorphTest {
    private val eps = 0.01f
    private val lineText = Rect(48f, 24f, 248f, 60f)
    private val postText = Rect(0f, 54f, 340f, 150f)

    private fun transform(line: Rect, a: Float, post: Rect, b: Float, o: Float, isPost: Boolean) =
        LineMorphMath.transform(line, a, post, b, o, isPost)!!

    private fun assertMove(scale: Float, x: Float, y: Float, t: LineMorphMath.Transform) {
        assertEquals(scale, t.scale, eps); assertEquals(x, t.x, eps); assertEquals(y, t.y, eps)
    }

    @Test fun `the post's text starts on the line's, at its font size, and ends in place`() {
        assertMove(14f / 17f, 48f, -30f, transform(lineText, 14f, postText, 17f, 0f, isPost = true))
        assertMove(1f, 0f, 0f, transform(lineText, 14f, postText, 17f, 1f, isPost = true))
    }

    @Test fun `both texts share one place and one size all the way`() {
        for (o in listOf(0f, 0.3f, 0.7f, 1f)) {
            val a = transform(lineText, 14f, postText, 17f, o, isPost = false)
            val b = transform(lineText, 14f, postText, 17f, o, isPost = true)
            assertEquals(lineText.left + a.x, postText.left + b.x, eps)
            assertEquals(lineText.top + a.y, postText.top + b.y, eps)
            assertEquals(14f * a.scale, 17f * b.scale, eps)
        }
    }

    @Test fun `the avatar grows from the line's size to its own`() {
        val small = Rect(8f, 6f, 40f, 38f)
        val big = Rect(0f, 4f, 40f, 44f)
        assertMove(0.8f, 8f, 2f, transform(small, 0f, big, 0f, 0f, isPost = true))
        assertMove(1f, 0f, 0f, transform(small, 0f, big, 0f, 1f, isPost = true))
    }

    @Test fun `a picture never travels, and never shows with the other form's words`() {
        assertFalse(LinePart.MEDIA.travels)
        var o = 0f
        while (o <= 1f) {
            // The line's picture against the post's wider words, then the post's against the line's.
            val linePicture = LineMorphMath.partAlpha(LinePart.MEDIA, isPost = false, o) * LineMorphMath.lineAlpha(o)
            val postPicture = LineMorphMath.partAlpha(LinePart.MEDIA, isPost = true, o) * LineMorphMath.postAlpha(o)
            assertTrue("$o", linePicture == 0f || LineMorphMath.postAlpha(o) == 0f)
            assertTrue("$o", postPicture == 0f || LineMorphMath.lineAlpha(o) == 0f)
            o += 0.01f
        }
        assertEquals(1f, LineMorphMath.partAlpha(LinePart.MEDIA, isPost = false, 0f), 0f)
        assertEquals(1f, LineMorphMath.partAlpha(LinePart.MEDIA, isPost = true, 1f), 0f)
    }

    @Test fun `the growing words stay above the post's picture, which starts under them`() {
        for (i in 0..20) {
            val t = transform(lineText, 14f, postText, 17f, i / 20f, isPost = true)
            assertTrue(postText.top + t.y + postText.height * t.scale <= postText.bottom + eps)
        }
    }

    @Test fun `a part with no size stays where it is`() =
        assertNull(LineMorphMath.transform(Rect.Zero, 14f, postText, 17f, 0.5f, isPost = true))

    @Test fun `the tapped line is never blank`() {
        assertEquals(1f, LineMorphMath.lineAlpha(0f), 0f)
        assertEquals(1f, LineMorphMath.postAlpha(1f), 0f)
        assertEquals(0f, LineMorphMath.lineAlpha(1f), 0f)
        var o = 0f
        while (o <= 1f) {
            val covered = 1f - (1f - LineMorphMath.lineAlpha(o)) * (1f - LineMorphMath.postAlpha(o))
            assertTrue("$o", covered > 0.9f)
            o += 0.01f
        }
    }

    @Test fun `the height goes from the line's to the post's`() {
        val slot = LineSlot().apply { lineHeight = 60; postHeight = 460; height = 60 }
        assertEquals(60, slot.heightAt(0f))
        assertEquals(260, slot.heightAt(0.5f))
        assertEquals(460, slot.heightAt(1f))
        // Only one form measured yet: it holds.
        slot.postHeight = 0
        assertEquals(60, slot.heightAt(0.5f))
    }

    @Test fun `a line turned round goes back from where it is`() {
        val move = LineMove(0f)
        move.head(open = true)
        move.step(0.6f)
        move.head(open = false)
        assertEquals(0.6f, move.opennessAt(0f), 0f)
        assertEquals(0.3f, move.opennessAt(0.5f), eps)
        move.step(1.01f)
        assertEquals(0f, move.openness, 0f)
    }
}
