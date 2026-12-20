package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText

/**
 * The feed's Reposts toggle (issue #3977): the repost icon has no filled
 * form, so its tint alone was the only sign of its state. On, the icon sits
 * in a tinted circle; off, it is grey and struck through. TalkBack reads
 * "Reposts, On" / "Reposts, Off". Shown on Following and By person.
 * iOS twin: Views/Feed/RepostsToggleButton.swift.
 */
@Composable
internal fun RepostsToggleButton(isOn: Boolean, onToggle: () -> Unit) {
    val primary = LocalNostrVaultColors.current.primary
    IconButton(
        onClick = onToggle,
        modifier = Modifier.size(32.dp).semantics {
            contentDescription = "Reposts"
            stateDescription = if (isOn) "On" else "Off"
            role = Role.Switch
        },
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .size(28.dp)
                .background(if (isOn) primary.copy(alpha = 0.18f) else androidx.compose.ui.graphics.Color.Transparent, CircleShape),
        ) {
            Icon(
                imageVector = NostrVaultIcons.Repost,
                contentDescription = null,
                tint = if (isOn) primary else SecondaryText,
                modifier = Modifier.size(18.dp),
            )
            if (!isOn) {
                Box(
                    Modifier
                        .size(width = 2.dp, height = 22.dp)
                        .rotate(-45f)
                        .background(SecondaryText, RoundedCornerShape(1.dp)),
                )
            }
        }
    }
}
