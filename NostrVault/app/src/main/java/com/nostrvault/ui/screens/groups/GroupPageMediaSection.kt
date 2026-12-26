package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.nostrvault.data.model.MediaPolicy
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.components.MediaSourceKey
import com.nostrvault.ui.components.MediaZoomSources
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.components.TapToLoadPhoto
import com.nostrvault.ui.components.mediaZoomSource
import com.nostrvault.ui.components.rememberPhotoLoad
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.ui.theme.WindowBackground

private const val COLUMNS = 3

/**
 * "Photos and videos" on a group's page: the newest six, and See all. Nothing
 * when the messages have none. Apple twin: Views/Groups/GroupPageMediaSection.swift.
 */
@Composable
internal fun GroupPageMediaSection(media: List<GroupPage.Media>, nameOf: (String) -> String, onSeeAll: () -> Unit) {
    if (media.isEmpty()) return
    val origin = remember { MediaZoomSources.newOrigin() }
    GroupPageSection("Photos and videos", more = "See all".takeIf { media.size > GroupPage.MEDIA_CELLS }, onMore = onSeeAll) {
        Column(Modifier.clip(RoundedCornerShape(16.dp)), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            media.take(GroupPage.MEDIA_CELLS).withIndex().chunked(COLUMNS).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                    row.forEach { (i, _) -> MediaCell(media, i, origin, nameOf, Modifier.weight(1f)) }
                    repeat(COLUMNS - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

/** Every photo and video in the messages the page has. */
@Composable
internal fun GroupPageMediaView(media: List<GroupPage.Media>, nameOf: (String) -> String, onBack: () -> Unit) {
    val origin = remember { MediaZoomSources.newOrigin() }
    Scaffold(topBar = { GroupSubPageBar("Photos and videos", onBack) }, containerColor = WindowBackground) { padding ->
        LazyVerticalGrid(
            columns = GridCells.Adaptive(110.dp),
            horizontalArrangement = Arrangement.spacedBy(3.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
            modifier = Modifier.fillMaxSize().padding(padding),
        ) {
            itemsIndexed(media, key = { _, m -> m.url }) { i, _ -> MediaCell(media, i, origin, nameOf, Modifier.fillMaxWidth()) }
        }
    }
}

@Composable
private fun MediaCell(all: List<GroupPage.Media>, index: Int, origin: Long, nameOf: (String) -> String, modifier: Modifier) {
    val item = all[index]
    GroupPageTile(
        item,
        modifier.aspectRatio(1f).mediaZoomSource(MediaSourceKey(origin, index), crop = !item.isVideo)
            .clickable(role = Role.Button) {
                FullScreenMediaRouter.open(all.map { if (it.isVideo) GroupChatMedia.viewerLink(it.url) else it.url }, index, origin, minimize = false)
            }
            .semantics(mergeDescendants = true) { contentDescription = (if (item.isVideo) "Video from " else "Photo from ") + nameOf(item.sender) },
    )
}

/**
 * A photo, or a video's frame with a play mark, filling its square. Loaded as
 * the chat's are: small copies and tap-to-load in Low data.
 */
@Composable
internal fun GroupPageTile(media: GroupPage.Media, modifier: Modifier = Modifier) {
    Box(modifier.background(TertiaryGroupedBg)) {
        val photo = if (media.isVideo) null else rememberPhotoLoad(media.url, media.imeta?.hint, MediaPolicy.PhotoPurpose.CHAT)
        if (photo != null && photo.isTap) {
            TapToLoadPhoto(media.url, photo.sizeLabel, Modifier.matchParentSize())
            return@Box
        }
        RetryableAsyncImage(
            model = photo?.model ?: media.imeta?.poster ?: media.url,
            readCap = photo?.readCap ?: 0,
            tapUrl = media.url,
            contentDescription = null,
            contentScale = ContentScale.Crop,
            sizePx = TILE_PX,
            modifier = Modifier.matchParentSize(),
        )
        if (media.isVideo) Icon(
            NostrVaultIcons.PlayArrow, null, tint = Color.White,
            modifier = Modifier.align(Alignment.BottomEnd).padding(6.dp).size(22.dp),
        )
    }
}

private const val TILE_PX = 440
