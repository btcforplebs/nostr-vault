package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.*

/** Whether the glyph fits between the relay row and the dock. */
internal object DMInboxEmptyFit {
    /** The bar, the relay row, the glyph, the words and the dock, one on top of the other. */
    private const val NEEDS = 720
    /** What larger text adds to them. */
    private const val PER_TEXT_STEP = 200

    fun showsGlyph(windowHeightDp: Int, fontScale: Float): Boolean =
        windowHeightDp >= NEEDS + (fontScale - 1f).coerceAtLeast(0f) * PER_TEXT_STEP
}

/**
 * iOS DMInboxView's empty state: the two-bubble glyph on soft rings, centred,
 * and where to start one. An item of the list, so pull-to-refresh still works.
 * A short window keeps only the words, so they end above the dock.
 */
@Composable
internal fun DMInboxEmptyState() {
    val colors = LocalNostrVaultColors.current
    val hasRoom = DMInboxEmptyFit.showsGlyph(LocalConfiguration.current.screenHeightDp, LocalDensity.current.fontScale)
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(20.dp),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp, vertical = if (hasRoom) 40.dp else 20.dp)
            .semantics(mergeDescendants = true) {},
    ) {
        if (hasRoom) Box(contentAlignment = Alignment.Center, modifier = Modifier.size(130.dp)) {
            Box(Modifier.size(130.dp).background(colors.primary.copy(alpha = 0.05f), CircleShape))
            Box(Modifier.size(100.dp).background(colors.primary.copy(alpha = 0.08f), CircleShape))
            Icon(
                imageVector = NostrVaultIcons.DMs,
                contentDescription = null,
                modifier = Modifier
                    .size(36.dp)
                    .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                    .drawWithContent {
                        drawContent()
                        drawRect(
                            Brush.linearGradient(listOf(colors.primary, colors.primaryLight)),
                            blendMode = BlendMode.SrcIn,
                        )
                    },
            )
        }
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = "No Messages Yet",
                color = PrimaryText,
                fontSize = 18.sp,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = "Start an encrypted conversation\nwith the compose button above",
                color = SecondaryText,
                fontSize = 14.sp,
                lineHeight = 20.sp,
                textAlign = TextAlign.Center,
            )
        }
    }
}
