package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Holds a card at its full height from the first frame, whatever it shows:
 * loading, loaded or failed. A card that grew or shrank when its content
 * arrived moved every post under it while someone was reading.
 *
 * The height comes from the lines the card can show at most, laid out in
 * their own type, so it follows the text size setting. The content is drawn
 * on top and never changes it. iOS: `CardSpace.swift`.
 */
@Composable
internal fun CardSpace(
    shape: CardShape,
    modifier: Modifier = Modifier,
    alignment: Alignment = Alignment.TopStart,
    content: @Composable BoxScope.() -> Unit,
) {
    Box(modifier.fillMaxWidth()) {
        Column(
            verticalArrangement = Arrangement.spacedBy(shape.spacing),
            modifier = Modifier
                .padding(top = shape.picture)
                .heightIn(min = shape.minHeight)
                // Takes its room, draws nothing, says nothing.
                .drawWithContent {}
                .clearAndSetSemantics {},
        ) {
            for (line in shape.lines) {
                Text(
                    "Ag",
                    fontSize = line.size,
                    fontWeight = line.weight,
                    lineHeight = line.height,
                    minLines = line.count,
                    maxLines = line.count,
                )
            }
        }
        Box(Modifier.matchParentSize(), contentAlignment = alignment, content = content)
    }
}

/** The most a card shows: its text lines, and the picture beside or above them. */
internal data class CardShape(
    val lines: List<Line>,
    val spacing: Dp,
    /** Height of a picture beside the lines; the card is never shorter. */
    val minHeight: Dp = 0.dp,
    /** Height of a picture above the lines, with the gap to them. */
    val picture: Dp = 0.dp,
) {
    /** [height] as the card's own `Text` sets it; left out where that leaves it out. */
    data class Line(
        val size: TextUnit,
        val weight: FontWeight? = null,
        val height: TextUnit = TextUnit.Unspecified,
        val count: Int = 1,
    )

    companion object {
        /**
         * A link preview: 72 dp picture, a two-line title, a line of
         * description, the site. A one-line title leaves room for a second
         * line of description.
         */
        val LINK = CardShape(
            minHeight = 72.dp,
            spacing = 2.dp,
            lines = listOf(
                Line(13.sp, FontWeight.SemiBold, 17.sp, count = 2),
                Line(12.sp, height = 16.sp),
                Line(10.sp),
            ),
        )

        /** A Wavlake song: 52 dp artwork, title, artist and "Wavlake". */
        val SONG = CardShape(
            minHeight = 52.dp,
            spacing = 0.dp,
            lines = listOf(Line(15.sp, FontWeight.SemiBold), Line(13.sp), Line(11.sp, FontWeight.SemiBold)),
        )

        /** Under a YouTube thumbnail: a two-line title and the channel. */
        val VIDEO_CAPTION = CardShape(
            spacing = 2.dp,
            lines = listOf(Line(15.sp, FontWeight.SemiBold, 19.sp, count = 2), Line(12.sp)),
        )

        /** Under a live stream's picture: a two-line title and the host. */
        val STREAM_CAPTION = CardShape(
            spacing = 4.dp,
            lines = listOf(Line(14.sp, FontWeight.Bold, count = 2), Line(11.sp)),
        )

        /** A live stream's picture. */
        val STREAM_PICTURE = 170.dp

        /** The whole stream card inside its 10 dp padding, for what stands in for it. */
        val STREAM = STREAM_CAPTION.copy(picture = STREAM_PICTURE)
    }
}
