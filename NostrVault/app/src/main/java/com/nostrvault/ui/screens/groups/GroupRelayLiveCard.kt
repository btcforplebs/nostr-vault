package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.LiveStream
import com.nostrvault.ui.components.LiveStreamRouter
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.util.CleanMode

/**
 * Someone streaming from a relay right now, on its page. From someone outside
 * your web only the fact shows: no picture is fetched and their title isn't
 * shown, as the group chats fold them. Apple twin: Views/Groups/GroupRelayLiveCard.swift.
 */
@Composable
internal fun GroupRelayLiveCard(stream: LiveStream, profiles: Map<String, FeedProfile>, web: GroupPageWeb, viewModel: GroupRelayViewModel) {
    val author = stream.authorPubkey
    LaunchedEffect(author) { viewModel.fetchProfiles(listOf(author)) }
    val inWeb = web.showsFace(author)
    val title = stream.title?.takeIf { inWeb }?.let(CleanMode::shown) ?: "Live stream"
    val name = CleanMode.shown(viewModel.nameOf(author, profiles))
    val watch = { LiveStreamRouter.open(stream) }
    Box(
        Modifier.fillMaxWidth().height(172.dp).clip(RoundedCornerShape(20.dp))
            .background(LocalNostrVaultColors.current.primary.copy(alpha = 0.25f))
            .clickable(onClick = watch)
            .clearAndSetSemantics {
                contentDescription = "Live: $title, $name"
                role = Role.Button
                onClick("Watch") { watch(); true }
            },
    ) {
        val image = stream.imageUrl?.takeIf { inWeb && it.lowercase().startsWith("https://") }
        if (image != null) RetryableAsyncImage(model = image, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize())
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.7f))))
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(12.dp).background(ErrorRed, CircleShape).padding(horizontal = 8.dp, vertical = 3.dp),
        ) {
            Icon(NostrVaultIcons.Live, null, tint = Color.White, modifier = Modifier.size(14.dp))
            Text("Live", color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 5.dp))
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.align(Alignment.BottomStart).padding(12.dp)) {
            GroupPageFace(author, 30.dp, profiles, web)
            Column(Modifier.padding(start = 10.dp)) {
                Text(title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(name, color = Color.White, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
