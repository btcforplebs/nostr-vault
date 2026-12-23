package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextOverflow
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
                CardText("Ag", line, minLines = line.count)
            }
        }
        Box(Modifier.matchParentSize(), contentAlignment = alignment, content = content)
    }
}

/**
 * One of a held card's texts. The card's own words and the lines [CardSpace]
 * holds for them are both set by this, so they are as tall as each other.
 *
 * Every line is [CardShape.Line.height] tall in any script. Left to itself,
 * Compose gives the first and last line the font's own height, and Japanese,
 * Chinese and Thai fonts are taller than the Latin one the room is held with.
 */
@Composable
internal fun CardText(
    text: String,
    line: CardShape.Line,
    modifier: Modifier = Modifier,
    color: Color = Color.Unspecified,
    minLines: Int = 1,
    maxLines: Int = line.count,
) {
    Text(
        text = text,
        modifier = modifier,
        color = color,
        minLines = minLines,
        maxLines = maxLines,
        overflow = TextOverflow.Ellipsis,
        style = LocalTextStyle.current.merge(line.style),
    )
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
    /** [height] is each line's, whatever the script; [count] the most lines held. */
    data class Line(
        val size: TextUnit,
        val height: TextUnit,
        val weight: FontWeight = FontWeight.Normal,
        val count: Int = 1,
    ) {
        val style: TextStyle
            get() = TextStyle(
                fontSize = size,
                fontWeight = weight,
                lineHeight = height,
                lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None),
            )
    }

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
                Line(13.sp, 17.sp, FontWeight.SemiBold, count = 2),
                Line(12.sp, 16.sp),
                Line(10.sp, 14.sp),
            ),
        )

        /** A Wavlake song: 52 dp artwork, title, artist and "Wavlake". */
        val SONG = CardShape(
            minHeight = 52.dp,
            spacing = 0.dp,
            lines = listOf(Line(15.sp, 19.sp, FontWeight.SemiBold), Line(13.sp, 17.sp), Line(11.sp, 15.sp, FontWeight.SemiBold)),
        )

        /** Under a YouTube thumbnail: a two-line title and the channel. */
        val VIDEO_CAPTION = CardShape(
            spacing = 2.dp,
            lines = listOf(Line(15.sp, 19.sp, FontWeight.SemiBold, count = 2), Line(12.sp, 16.sp)),
        )

        /** Under a live stream's picture: a two-line title and the host. */
        val STREAM_CAPTION = CardShape(
            spacing = 4.dp,
            lines = listOf(Line(14.sp, 19.sp, FontWeight.Bold, count = 2), Line(11.sp, 15.sp)),
        )

        /** A live stream's picture. */
        val STREAM_PICTURE = 170.dp

        /** The whole stream card inside its 10 dp padding, for what stands in for it. */
        val STREAM = STREAM_CAPTION.copy(picture = STREAM_PICTURE)
    }
}
