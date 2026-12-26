package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.groups.GroupImeta
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.components.MediaAspectCache
import com.nostrvault.ui.components.learnMediaShape
import com.nostrvault.ui.components.MediaSourceKey
import com.nostrvault.ui.components.MediaZoomSources
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.components.TapToLoadPhoto
import com.nostrvault.ui.components.rememberPhotoLoad
import com.nostrvault.data.model.MediaPolicy
import com.nostrvault.ui.components.mediaZoomSource
import com.nostrvault.ui.components.videoBoxRatio

/** The tallest one photo or video stands in a bubble; a taller one is drawn narrower, at its own shape. */
private const val MAX_HEIGHT_DP = 400f

/** Pixels a side a bubble photo decodes to: sharp at 300dp wide on a 3x screen, not the camera's full size. */
private const val DECODE_PX = 1080

/**
 * The photos and videos in a group message (step 6, chat UX item 1), above its words. Each keeps its own shape
 * (`imeta dim`, else the decoded size), as wide as the bubble, never cropped to a square; gifs animate (the app's
 * image loader decodes them); tap opens the full-screen viewer. They come from [GroupChatMedia.parts] of the message.
 * Apple twin: GroupChatView's bubble media.
 */
@Composable
fun GroupBubblePhotos(
    photos: List<String>,
    modifier: Modifier = Modifier,
    videos: List<String> = emptyList(),
    media: List<GroupImeta> = emptyList(),
) {
    if (photos.isEmpty() && videos.isEmpty()) return
    val origin = remember { MediaZoomSources.newOrigin() }
    val viewer = remember(photos, videos) { photos + videos.map(GroupChatMedia::viewerLink) }
    val meta = remember(media) { media.associateBy { it.url } }
    BoxWithConstraints(modifier) {
        val maxW = maxWidth.value
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            photos.forEachIndexed { index, url ->
                BubbleMedia(url, null, meta[url], maxW, MediaSourceKey(origin, index)) {
                    FullScreenMediaRouter.open(viewer, index, origin, minimize = false)
                }
            }
            videos.forEachIndexed { index, url ->
                val m = meta[url]
                BubbleMedia(url, m?.poster ?: url, m, maxW, MediaSourceKey(origin, photos.size + index)) {
                    FullScreenMediaRouter.open(viewer, photos.size + index, origin, minimize = false)
                }
            }
        }
    }
}

/** One photo, or a video's first frame (or poster) when [frame] is set, at its own shape. */
@Composable
private fun BubbleMedia(url: String, frame: String?, meta: GroupImeta?, maxWidth: Float, key: MediaSourceKey, onTap: () -> Unit) {
    val video = frame != null
    val hinted = meta?.ratio
    var decoded by remember(url) { mutableStateOf(MediaAspectCache.get(url)) }
    val ratio = if (video) videoBoxRatio(hinted, decoded) else hinted ?: decoded
    val (w, h) = GroupChatMedia.boxSize(maxWidth, MAX_HEIGHT_DP, ratio)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(w.dp, h.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(if (video) Color.Black else Color.Black.copy(alpha = 0.08f))
            .mediaZoomSource(key)
            .clickable(onClick = onTap)
            .then(if (video) Modifier.semantics { contentDescription = "Video" } else Modifier),
    ) {
        // A chat photo: the original as today; in Low data the small copy, a tap over 5 MB, else read up to 5 MB (MediaPolicy).
        val photo = if (video) null else rememberPhotoLoad(url, meta?.hint, MediaPolicy.PhotoPurpose.CHAT)
        if (photo != null && photo.isTap) {
            TapToLoadPhoto(url, photo.sizeLabel, Modifier.matchParentSize())
            return@Box
        }
        RetryableAsyncImage(
            model = frame ?: photo?.model ?: url,
            readCap = photo?.readCap ?: 0,
            tapUrl = url,
            contentDescription = if (video) null else "Photo",
            contentScale = ContentScale.Fit,
            modifier = Modifier.matchParentSize(),
            // The box starts at a guessed shape and grows to the real one: decode for the bubble's full size.
            sizePx = DECODE_PX,
            onLoaded = { size: Size ->
                if (size.width > 0f && size.height > 0f && size.width.isFinite() && size.height.isFinite()) {
                    val r = size.width / size.height
                    learnMediaShape(hinted, url, shown = frame ?: photo?.model ?: url, r)
                    decoded = r
                }
            },
        )
        if (video) Icon(Icons.Filled.PlayCircle, contentDescription = null, tint = Color.White.copy(alpha = 0.9f), modifier = Modifier.size(44.dp))
    }
}
