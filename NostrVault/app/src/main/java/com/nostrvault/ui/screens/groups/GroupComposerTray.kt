package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayCircle
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.decode.VideoFrameDecoder
import coil.request.ImageRequest
import com.nostrvault.ui.screens.dm.DMAttachmentRow
import com.nostrvault.ui.screens.dm.DMAttachmentThumbnail
import com.nostrvault.ui.screens.dm.DMPickedItem

/**
 * The photos, videos and Vault items waiting over the group's message box, in send order, each with
 * an ✕ (the DM tray's row, DMAttachmentRow); one that couldn't be uploaded is outlined in red with why.
 * Apple twin: DMAttachmentRow in GroupChatView.
 */
@Composable
internal fun GroupComposerTray(items: List<DMPickedItem<GroupMediaSender.Item>>, isSending: Boolean, onRemove: (Long) -> Unit) {
    DMAttachmentRow(items, isSending, onRemove) { media, modifier ->
        when (media) {
            is GroupMediaSender.Item.Picked -> DMAttachmentThumbnail(media.uri, modifier)
            is GroupMediaSender.Item.Hosted -> HostedThumbnail(media, modifier)
        }
    }
}

/** A Vault item's tile: the copy on this device when there is one, else its link; a video shows its first frame. */
@Composable
private fun HostedThumbnail(media: GroupMediaSender.Item.Hosted, modifier: Modifier) {
    val context = LocalContext.current
    val item = media.item
    Box(modifier, contentAlignment = Alignment.Center) {
        AsyncImage(
            model = ImageRequest.Builder(context).data(item.localFile ?: item.displayUrl)
                .apply { if (item.isVideo) decoderFactory(VideoFrameDecoder.Factory()) }.build(),
            contentDescription = if (item.isVideo) "Attached video from your Vault" else "Attached photo from your Vault",
            contentScale = ContentScale.Crop,
            modifier = Modifier.matchParentSize(),
        )
        if (item.isVideo) Icon(Icons.Filled.PlayCircle, contentDescription = null, tint = Color.White, modifier = Modifier.size(22.dp))
    }
}
