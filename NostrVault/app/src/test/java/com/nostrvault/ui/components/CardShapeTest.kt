package com.nostrvault.ui.components

import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a card keeps room for while it loads. */
class CardShapeTest {
    /** A one-line title gives its second line to the description, which then needs two of its own. */
    @Test fun aShortTitleLeavesRoomForTheSecondLineOfDescription() {
        val (title, description, site) = CardShape.LINK.lines
        assertEquals(listOf(2, 1, 1), listOf(title.count, description.count, site.count))
        assertTrue(title.height.value >= description.height.value)
    }

    /** Without these a Japanese, Chinese or Thai line is taller than the one held for it. */
    @Test fun everyLineHasItsOwnHeightInAnyScript() {
        for (shape in listOf(CardShape.LINK, CardShape.SONG, CardShape.VIDEO_CAPTION, CardShape.STREAM)) {
            for (line in shape.lines) {
                assertEquals(line.height, line.style.lineHeight)
                assertEquals(LineHeightStyle.Trim.None, line.style.lineHeightStyle?.trim)
                assertEquals(LineHeightStyle.Alignment.Center, line.style.lineHeightStyle?.alignment)
                // Room for the glyphs themselves, so neighbouring lines don't touch.
                assertTrue("$line", line.height.value >= line.size.value * 1.25f)
            }
        }
    }

    @Test fun titlesUnderAPictureKeepTwoLines() {
        assertEquals(2, CardShape.VIDEO_CAPTION.lines.first().count)
        assertEquals(2, CardShape.STREAM_CAPTION.lines.first().count)
    }

    /** What stands in for a stream is as tall as its picture and caption together. */
    @Test fun aStreamsStandInKeepsThePictureAndTheCaption() {
        assertEquals(CardShape.STREAM_PICTURE, CardShape.STREAM.picture)
        assertEquals(CardShape.STREAM_CAPTION.lines, CardShape.STREAM.lines)
        assertEquals(CardShape.STREAM_CAPTION.spacing, CardShape.STREAM.spacing)
    }

    @Test fun aCardIsNeverShorterThanThePictureBesideItsLines() {
        assertEquals(72.dp, CardShape.LINK.minHeight)
        assertEquals(52.dp, CardShape.SONG.minHeight)
    }
}
