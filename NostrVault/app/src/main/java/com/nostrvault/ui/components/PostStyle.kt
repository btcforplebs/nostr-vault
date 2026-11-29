package com.nostrvault.ui.components

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.LocalNostrVaultColors

/**
 * Appearance → Posts: how a list of posts is drawn. Setting key `postStyle`
 * ([com.nostrvault.relay.HavenConfig.postStyle]), shared with iOS and web.
 *
 * - [CARDED]: each post on its own rounded card with a gap around it (the default).
 * - [UNCARDED]: posts stacked flat, edge to edge, with one thin glowing accent
 *   line between them where the card gap was.
 */
enum class PostStyle(val key: String) {
    CARDED("carded"),
    UNCARDED("uncarded");

    companion object {
        /** An unknown or empty value reads as Carded, so a newer setting never breaks an older app. */
        fun from(value: String?): PostStyle = entries.firstOrNull { it.key == value } ?: CARDED
    }
}

/** Provided once in MainActivity from the config. */
val LocalPostStyle = compositionLocalOf { PostStyle.CARDED }

/** True when posts draw without their card (no fill, outline or corners). */
val isUncarded: Boolean
    @Composable @ReadOnlyComposable get() = LocalPostStyle.current == PostStyle.UNCARDED

/** The band the glowing line sits in, in Uncarded: the line plus its glow. */
val PostDividerBand = 5.dp

/**
 * A post's place in a list. Carded: [horizontal] and [vertical] padding, so
 * the card floats with a gap around it. Uncarded: full width, no gap, and a
 * glowing accent line along the bottom, so posts sit flat one under another.
 */
fun Modifier.postRow(horizontal: Dp, vertical: Dp): Modifier = composed {
    if (LocalPostStyle.current == PostStyle.UNCARDED) {
        val accent = LocalNostrVaultColors.current.primary
        this
            .drawBehind { drawPostDivider(accent, size.height - PostDividerBand.toPx() / 2) }
            .padding(bottom = PostDividerBand)
    } else {
        this.padding(horizontal = horizontal, vertical = vertical)
    }
}

/**
 * One thin accent line across the full width at [centerY], with a soft glow
 * above and below it: two wide faint strokes under a 1dp bright one.
 */
fun DrawScope.drawPostDivider(accent: Color, centerY: Float) {
    val core = 1.dp.toPx()
    listOf(5.dp to 0.08f, 3.dp to 0.18f).forEach { (width, alpha) ->
        drawLine(accent.copy(alpha = alpha), Offset(0f, centerY), Offset(size.width, centerY), width.toPx())
    }
    drawLine(accent.copy(alpha = 0.85f), Offset(0f, centerY), Offset(size.width, centerY), core)
}
