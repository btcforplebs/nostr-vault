package com.nostrvault.ui.screens.calls

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

internal val CallRed = Color(0xFFE5484D)
internal val CallGreen = Color(0xFF30A46C)
internal val CallBackdrop = Color(0xFF101114)

/** A round call button with its word under it (Mute, Speaker, End…). */
@Composable
internal fun CallRoundButton(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    on: Boolean = false,
    color: Color? = null,
    enabled: Boolean = true,
    size: Int = 64,
) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        FilledIconButton(
            onClick = onClick,
            enabled = enabled,
            shape = CircleShape,
            colors = IconButtonDefaults.filledIconButtonColors(
                containerColor = color ?: if (on) Color.White else Color.White.copy(alpha = 0.16f),
                contentColor = if (color == null && on) Color.Black else Color.White,
                disabledContainerColor = Color.White.copy(alpha = 0.08f),
                disabledContentColor = Color.White.copy(alpha = 0.4f),
            ),
            modifier = androidx.compose.ui.Modifier.size(size.dp),
        ) { Icon(icon, contentDescription = label) }
        Text(label, color = Color.White.copy(alpha = 0.85f), fontSize = 12.sp)
    }
}
