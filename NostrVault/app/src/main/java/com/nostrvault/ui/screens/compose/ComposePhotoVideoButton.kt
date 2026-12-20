package com.nostrvault.ui.screens

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The composer's Photo/Video button: a tap opens the system picker for photos
 * and videos together; a long-press offers "Pick from your media" (files
 * already on your servers). iOS: ComposeView photoVideoButton.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ComposePhotoVideoButton(enabled: Boolean, onPick: () -> Unit, onPickFromServers: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    var menu by remember { mutableStateOf(false) }
    Box {
        Box(
            Modifier
                .size(40.dp)
                .clip(CircleShape)
                .background(colors.primary.copy(alpha = 0.1f), CircleShape)
                .combinedClickable(
                    enabled = enabled,
                    role = Role.Button,
                    onClickLabel = "Add photos or videos",
                    onLongClickLabel = "More ways to add media",
                    onLongClick = { menu = true },
                    onClick = onPick,
                ),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Default.PhotoLibrary,
                contentDescription = "Photo or video",
                tint = colors.primary.copy(alpha = if (enabled) 1f else 0.38f),
                modifier = Modifier.size(20.dp),
            )
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(
                text = { Text("Pick from your media") },
                leadingIcon = { Icon(NostrVaultIcons.Blossom, null, tint = colors.primary) },
                onClick = { menu = false; onPickFromServers() },
            )
        }
    }
}
