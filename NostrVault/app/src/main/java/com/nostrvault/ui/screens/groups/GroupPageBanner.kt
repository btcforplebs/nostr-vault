package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText

internal val GROUP_BANNER_HEIGHT = 176.dp

/**
 * The top of a group's or a relay's page: its banner, or its picture blurred,
 * or a plain tint. Apple twin: Views/Groups/GroupPageBanner.swift.
 */
@Composable
internal fun GroupPageBanner(banner: String?, picture: String?) {
    val context = LocalContext.current
    Box(
        Modifier.fillMaxWidth().height(GROUP_BANNER_HEIGHT).clipToBounds()
            .background(LocalNostrVaultColors.current.primary.copy(alpha = 0.25f)),
    ) {
        if (banner != null) {
            AsyncImage(model = banner, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        } else if (picture != null) {
            // Decoded tiny: soft on Android 11 and older too, where Modifier.blur does nothing.
            val small = remember(picture) { ImageRequest.Builder(context).data(picture).size(48).build() }
            AsyncImage(
                model = small, contentDescription = null, contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize().scale(1.5f).blur(22.dp),
            )
        }
        // Keeps the bar's buttons and the clock readable on a bright picture.
        Box(
            Modifier.fillMaxSize().background(
                Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.42f), Color.Black.copy(alpha = 0.05f), Color.Black.copy(alpha = 0.3f))),
            ),
        )
    }
}

/** A small mark and a few words under a name: "Open", "86 members". */
@Composable
internal fun GroupPageFact(text: String, icon: ImageVector) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = SecondaryText, modifier = Modifier.size(14.dp))
        Text(text, color = SecondaryText, fontSize = 14.sp, maxLines = 1, modifier = Modifier.padding(start = 6.dp))
    }
}
