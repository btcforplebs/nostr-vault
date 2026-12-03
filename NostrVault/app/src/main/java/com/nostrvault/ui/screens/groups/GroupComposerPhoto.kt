package com.nostrvault.ui.screens.groups

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.nostrvault.ui.theme.NostrVaultIcons

/** The photo picked for the next group message, over the message box, with an x to take it off. */
@Composable
fun GroupComposerPhoto(photo: Uri, onRemove: () -> Unit) {
    Box(Modifier.padding(bottom = 6.dp).size(72.dp)) {
        AsyncImage(
            model = photo,
            contentDescription = "Photo to send",
            contentScale = ContentScale.Crop,
            modifier = Modifier.size(72.dp).clip(RoundedCornerShape(12.dp)),
        )
        IconButton(
            onClick = onRemove,
            modifier = Modifier.align(Alignment.TopEnd).size(24.dp).background(Color.Black.copy(alpha = 0.6f), CircleShape),
        ) {
            Icon(NostrVaultIcons.Dismiss, "Remove photo", tint = Color.White, modifier = Modifier.size(14.dp))
        }
    }
}
