package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.components.MediaSourceKey
import com.nostrvault.ui.components.MediaZoomSources
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.components.mediaZoomSource
import com.nostrvault.ui.screens.dm.DMVideoTile

/**
 * The photos and videos in a group message (step 6, chat UX item 1), above its words, as the DM bubble draws
 * them: tap opens the full-screen viewer. They come from [GroupChatMedia.parts] of the message.
 */
@Composable
fun GroupBubblePhotos(photos: List<String>, modifier: Modifier = Modifier, videos: List<String> = emptyList()) {
    if (photos.isEmpty() && videos.isEmpty()) return
    val origin = remember { MediaZoomSources.newOrigin() }
    val viewer = remember(photos, videos) { photos + videos.map(GroupChatMedia::viewerLink) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp), modifier = modifier) {
        photos.forEachIndexed { index, url ->
            RetryableAsyncImage(
                model = url,
                contentDescription = "Photo",
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .size(220.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .mediaZoomSource(MediaSourceKey(origin, index), crop = true)
                    .clickable { FullScreenMediaRouter.open(viewer, index, origin, minimize = false) },
            )
        }
        videos.forEachIndexed { index, _ ->
            androidx.compose.foundation.layout.Box(Modifier.clip(RoundedCornerShape(16.dp))) {
                DMVideoTile(size = 220.dp) { FullScreenMediaRouter.open(viewer, photos.size + index, origin, minimize = false) }
            }
        }
    }
}
