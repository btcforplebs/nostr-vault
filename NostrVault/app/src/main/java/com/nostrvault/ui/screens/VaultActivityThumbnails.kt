package com.nostrvault.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.nostrvault.data.model.VaultActivity
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.util.LinkPreviewPrefs

private const val SHOWN = 3

/** "1 picture", "2 videos", "1 picture and 1 video": what the strip reads out. */
internal fun thumbnailsDescription(media: List<VaultActivity.Thumb>): String {
    val videos = media.count { it.isVideo }
    val pictures = media.size - videos
    fun count(n: Int, one: String) = if (n == 1) "1 $one" else "$n ${one}s"
    return listOfNotNull(
        count(pictures, "picture").takeIf { pictures > 0 },
        count(videos, "video").takeIf { videos > 0 },
    ).joinToString(" and ")
}

/**
 * The media in a Vault-list line, as a tight row of small squares under its
 * words: pictures, and videos (files and YouTube) as their still with a play
 * mark. Three at most; the last one counts the rest. A picture opens the
 * media viewer on it, with the line's other pictures there to swipe; a video
 * opens the post ([onOpenPost]), where it plays. A GIF animates. A YouTube
 * still is a request to YouTube, so it waits for link previews (Settings →
 * Privacy), like the feed's YouTube card. iOS VaultActivityThumbnails.
 */
@Composable
internal fun VaultActivityThumbnails(
    media: List<VaultActivity.Thumb>,
    onOpenPost: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val visible = media.take(SHOWN)
    val hidden = media.size - visible.size
    val pictures = remember(media) { media.filter { !it.isVideo }.map { it.url } }
    val previews = LinkPreviewPrefs.loads(LocalContext.current)
    val shape = RoundedCornerShape(8.dp)
    Row(
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier.semantics(mergeDescendants = true) { contentDescription = thumbnailsDescription(media) },
    ) {
        visible.forEachIndexed { index, thumb ->
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(56.dp)
                    .clip(shape)
                    .background(if (thumb.isVideo) Color.Black else TertiaryGroupedBg)
                    .clickable {
                        if (thumb.isVideo) onOpenPost() else FullScreenMediaRouter.open(pictures, pictures.indexOf(thumb.url).coerceAtLeast(0))
                    },
            ) {
                if (thumb.kind != VaultActivity.ThumbKind.YOUTUBE || previews) {
                    AsyncImage(
                        model = thumb.imageUrl,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.size(56.dp),
                    )
                }
                val more = hidden > 0 && index == visible.size - 1
                if (more) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.size(56.dp).background(Color.Black.copy(alpha = 0.45f)),
                    ) {
                        Text("+$hidden", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                    }
                } else if (thumb.isVideo) {
                    // iOS VideoThumbnailView's play.circle.fill, scaled to the square.
                    Icon(
                        NostrVaultIcons.PlayCircle,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.9f),
                        modifier = Modifier.size(26.dp),
                    )
                }
            }
        }
    }
}
