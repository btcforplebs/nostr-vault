package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.navigation.FloatingButtonRow
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText

/**
 * The accent button in the bottom right corner that opens a tab's own panel:
 * My Web on WoT, My Relays on the relay river. It reports its width so the
 * mini player stops short of it.
 */
@Composable
internal fun FloatingPillButton(icon: ImageVector, text: String, description: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = LocalNostrVaultColors.current
    val density = LocalDensity.current
    val key = remember { Any() }
    DisposableEffect(key) { onDispose { FloatingButtonRow.report(key, null) } }
    Surface(
        onClick = onClick,
        shape = CircleShape,
        shadowElevation = 8.dp,
        color = colors.primary,
        modifier = modifier
            .onSizeChanged { FloatingButtonRow.report(key, with(density) { it.width.toDp() }) }
            .semantics { contentDescription = description },
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .background(Brush.linearGradient(listOf(colors.primary, colors.primaryLight)))
                .height(FloatingButtonRow.buttonHeight)
                .padding(horizontal = 18.dp),
        ) {
            Icon(icon, contentDescription = null, tint = PrimaryText, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(text, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.Bold)
        }
    }
}
