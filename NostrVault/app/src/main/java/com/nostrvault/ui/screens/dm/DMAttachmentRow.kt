package com.nostrvault.ui.screens.dm

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The photos and videos waiting above the DM box (Apple DMAttachmentRow): a thumbnail each in send
 * order with an ✕; one that failed gets a red outline and mark, and the first reason is written under.
 */
@Composable
internal fun DMAttachmentRow(
    items: List<DMPickedItem<Uri>>,
    isSending: Boolean,
    onRemove: (Long) -> Unit,
) = DMAttachmentRow(items, isSending, onRemove) { uri, modifier -> DMAttachmentThumbnail(uri = uri, modifier = modifier) }

/** The same row for a tray of anything (the group chat's holds Vault items too): [thumbnail] draws one tile. */
@Composable
internal fun <T> DMAttachmentRow(
    items: List<DMPickedItem<T>>,
    isSending: Boolean,
    onRemove: (Long) -> Unit,
    thumbnail: @Composable (T, Modifier) -> Unit,
) {
    Column(Modifier.padding(top = 8.dp)) {
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
        ) {
            items.forEach { item -> Tile(item, isSending, onRemove, thumbnail) }
        }
        val failed = items.filter { it.failure != null }
        failed.firstOrNull()?.failure?.let { reason ->
            Text(
                text = DMMultiAttach.failureLine(items.size, failed.size, reason),
                color = ErrorRed,
                fontSize = 12.sp,
                modifier = Modifier.padding(start = 14.dp, end = 14.dp, top = 4.dp),
            )
        }
    }
}

@Composable
private fun <T> Tile(item: DMPickedItem<T>, isSending: Boolean, onRemove: (Long) -> Unit, thumbnail: @Composable (T, Modifier) -> Unit) {
    val shape = RoundedCornerShape(10.dp)
    Box(Modifier.semantics { item.failure?.let { contentDescription = "Didn't send: $it" } }) {
        thumbnail(
            item.media,
            Modifier
                .size(64.dp)
                .clip(shape)
                .then(if (item.failure != null) Modifier.border(2.dp, ErrorRed, shape) else Modifier),
        )
        if (item.failure != null) {
            Icon(
                imageVector = NostrVaultIcons.ErrorCircle,
                contentDescription = null,
                tint = ErrorRed,
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(3.dp)
                    .size(16.dp)
                    .background(Color.White, CircleShape),
            )
        }
        IconButton(
            onClick = { onRemove(item.id) },
            enabled = !isSending,
            modifier = Modifier.align(Alignment.TopEnd).size(22.dp),
        ) {
            Icon(
                imageVector = NostrVaultIcons.Dismiss,
                contentDescription = "Remove",
                tint = PrimaryText,
                modifier = Modifier.size(16.dp),
            )
        }
    }
}

/** The send button's face (Apple DMSendButtonLabel): the arrow, "Send 5", or "Retry 2". */
@Composable
internal fun DMSendButtonFace(label: DMMultiAttach.SendLabel, enabled: Boolean, accent: Color) {
    val fill = if (enabled) accent else SecondaryText.copy(alpha = 0.25f)
    when (label) {
        DMMultiAttach.SendLabel.Arrow -> Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.size(34.dp).background(fill, CircleShape),
        ) {
            Icon(NostrVaultIcons.ArrowUp, contentDescription = "Send", tint = OnAccent, modifier = Modifier.size(18.dp))
        }
        is DMMultiAttach.SendLabel.Send -> Pill("Send ${label.count}", NostrVaultIcons.ArrowUp, fill)
        is DMMultiAttach.SendLabel.Retry -> Pill("Retry ${label.count}", NostrVaultIcons.Refresh, fill)
    }
}

@Composable
private fun Pill(title: String, icon: androidx.compose.ui.graphics.vector.ImageVector, fill: Color) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.height(34.dp).background(fill, CircleShape).padding(horizontal = 12.dp),
    ) {
        Icon(icon, contentDescription = null, tint = OnAccent, modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(4.dp))
        Text(title, color = OnAccent, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
    }
}
