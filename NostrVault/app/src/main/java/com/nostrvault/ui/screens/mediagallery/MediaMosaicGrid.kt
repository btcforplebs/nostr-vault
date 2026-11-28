package com.nostrvault.ui.screens

import com.nostrvault.ui.components.mediaTileContentScale
import com.nostrvault.ui.components.videoTileBackground
import com.nostrvault.ui.components.MeshMediaStatusOverlay
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.staggeredgrid.LazyStaggeredGridState
import androidx.compose.foundation.lazy.staggeredgrid.LazyVerticalStaggeredGrid
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridCells
import androidx.compose.foundation.lazy.staggeredgrid.StaggeredGridItemSpan
import androidx.compose.foundation.lazy.staggeredgrid.itemsIndexed as staggeredItemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.nostrvault.fips.FipsMediaRouter
import com.nostrvault.ui.theme.NostrVaultIcons
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The Vault › Media mosaic, shared by the Media tab and the compose / live
 * chat media picker (Logen 379f41c9: the picker matches the Media grid).
 * Each tile keeps its media's shape ([MediaMosaicLayout]) in fixed columns,
 * with the dated headings full-width and pinned ([PinnedGridHeader]).
 */
internal class MediaMosaicShapes(
    /** Shapes known before the grid went up, by sha256; never changed for a tile on screen. */
    val shapes: Map<String, Float>,
    /** The sections once local photos' shapes were read; null until then. */
    val sections: List<MediaDateSection>?,
    private val sizes: MediaMosaicSizes,
) {
    fun aspect(sha256: String): Float = MediaMosaicLayout.clampedAspect(shapes[sha256])
    fun learn(sha256: String, size: androidx.compose.ui.geometry.Size) = sizes.learn(sha256, size.width, size.height)
}

/**
 * Shapes learned before this visit, read once, so nothing on screen moves;
 * local photos' shapes read from their headers off the main thread before
 * their tiles show.
 */
@Composable
internal fun rememberMediaMosaicShapes(sections: List<MediaDateSection>): MediaMosaicShapes {
    val context = LocalContext.current
    val mosaicSizes = remember { MediaMosaicSizes.of(context) }
    val shapes = remember { HashMap(mosaicSizes.snapshot()) }
    val shapedSections by produceState<List<MediaDateSection>?>(initialValue = null, sections) {
        val unread = sections.flatMap { it.items }.filter { it.localFile != null && it.isImage && it.sha256 !in shapes }
        if (unread.isNotEmpty()) {
            val read = withContext(Dispatchers.IO) {
                unread.mapNotNull { item -> item.localFile?.let(MediaMosaicLayout::imageFileAspect)?.let { item.sha256 to it } }
            }
            for ((sha, aspect) in read) {
                if (shapes.putIfAbsent(sha, aspect) == null) mosaicSizes.learn(sha, aspect, 1f)
            }
        }
        value = sections
    }
    return MediaMosaicShapes(shapes, shapedSections, mosaicSizes)
}

/** The mosaic grid: each tile its media's own shape, in the shortest column, headings pinned. */
@Composable
internal fun MediaMosaicGrid(
    state: LazyStaggeredGridState,
    mosaic: MediaMosaicShapes,
    contentPadding: PaddingValues,
    /** Where the pinned heading sits: the top content padding. */
    pinnedTop: Dp,
    modifier: Modifier = Modifier,
    cell: @Composable (index: Int, item: BlossomMediaItem) -> Unit,
) {
    val sections = mosaic.sections.orEmpty()
    BoxWithConstraints(modifier) {
        LazyVerticalStaggeredGrid(
            state = state,
            columns = StaggeredGridCells.Fixed(MediaMosaicLayout.columnsFor(maxWidth.value)),
            contentPadding = contentPadding,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            verticalItemSpacing = 2.dp,
            modifier = Modifier.fillMaxSize(),
        ) {
            for (section in sections) {
                if (section.title.isNotEmpty()) {
                    item(
                        key = gridHeaderKey(section.title),
                        span = StaggeredGridItemSpan.FullLine,
                        contentType = "header",
                    ) {
                        MediaSectionHeader(section.title)
                    }
                }
                staggeredItemsIndexed(
                    items = section.items,
                    key = { _, item -> item.sha256 },
                    contentType = { _, _ -> "media" },
                ) { offset, item ->
                    cell(section.startIndex + offset, item)
                }
            }
        }
        // The grid's headings stay pinned at the top, as iOS's
        // LazyVGrid(pinnedViews: .sectionHeaders) and the list do.
        PinnedGridHeader(state = state, sections = sections, top = pinnedTop)
    }
}

/**
 * One mosaic tile: the picture (a video's frame) at its known shape, the mesh
 * status, a play mark on videos. [content] draws over it (the Media tab's menu).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun MediaMosaicTile(
    item: BlossomMediaItem,
    mosaic: MediaMosaicShapes,
    moderationTarget: String?,
    onTap: () -> Unit,
    onLongPress: () -> Unit,
    content: @Composable BoxScope.() -> Unit = {},
) {
    val context = LocalContext.current
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .aspectRatio(mosaic.aspect(item.sha256))
            .clip(RoundedCornerShape(2.dp))
            .videoTileBackground(item.isVideo)
            .combinedClickable(onClick = onTap, onLongClick = onLongPress),
    ) {
        if (item.isAudio) {
            AudioThumbnail(iconSize = 36.dp)
        } else {
            AsyncImage(
                model = vaultGridImageRequest(context, item, moderationTarget, FipsMediaRouter.ownerHex()),
                contentDescription = null,
                contentScale = mediaTileContentScale(item.isVideo),
                onSuccess = { mosaic.learn(item.sha256, it.painter.intrinsicSize) },
                modifier = Modifier.fillMaxSize(),
            )
            MeshMediaStatusOverlay(url = item.displayUrl, compact = true, modifier = Modifier.matchParentSize())
        }

        if (item.isVideo) {
            Icon(
                imageVector = NostrVaultIcons.PlayCircle,
                contentDescription = "Video",
                tint = Color.White.copy(alpha = 0.85f),
                modifier = Modifier.size(32.dp),
            )
        }
        content()
    }
}
