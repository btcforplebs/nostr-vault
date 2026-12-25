package com.nostrvault.ui.screens

import com.nostrvault.ui.components.mediaTileContentScale
import com.nostrvault.ui.components.videoTileBackground
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.util.Log
import com.nostrvault.ui.notification.LocalNotificationManager
import com.nostrvault.ui.theme.NostrVaultIcons
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.staggeredgrid.rememberLazyStaggeredGridState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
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
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
internal fun BlossomMediaPickerSheet(
    onDismiss: () -> Unit,
    onSelect: (BlossomMediaItem) -> Unit,
    /** Shared with the live stream chat, so the loader comes from the caller. */
    loadItems: suspend () -> List<BlossomMediaItem>,
    /**
     * Several at once (a chat's + menu, ChatAttachMenu): a tap marks photos and videos in order,
     * "Add 3" hands them over. Null keeps the one-tap pick ([onSelect]).
     */
    onSelectMany: ((List<BlossomMediaItem>) -> Unit)? = null,
    maxSelection: Int = 10,
) {
    // Marked for a several-at-once pick, in the order tapped.
    var marked by remember { mutableStateOf<List<BlossomMediaItem>>(emptyList()) }
    val context = LocalContext.current
    val lane = LocalNotificationManager.current
    val colors = LocalNostrVaultColors.current
    var blossomMedia by remember { mutableStateOf<List<BlossomMediaItem>>(emptyList()) }
    var isLoading by remember { mutableStateOf(true) }
    var unreachable by remember { mutableStateOf<String?>(null) }
    // The Media tab's type filter, shared both ways as on iOS.
    val (typeSelection, onTypeTap) = rememberMediaTypeSelection()
    // The Media tab's sort, so the headings match what that tab shows (iOS
    // reads the same MediaSortOption setting).
    // Changing it here changes the tab too, both ways, as iOS's shared @AppStorage.
    val sortPrefs = remember { context.getSharedPreferences(MEDIA_GALLERY_PREFS, Context.MODE_PRIVATE) }
    var sortOption by remember {
        mutableStateOf(MediaSortOption.fromKey(sortPrefs.getString(MediaSortOption.STORAGE_KEY, null)))
    }
    var showSortMenu by remember { mutableStateOf(false) }
    val shownMedia = remember(blossomMedia, typeSelection, sortOption) {
        sortOption.sorted(blossomMedia.filter { MediaTypeSelection.matches(typeSelection, it) })
    }
    val sections = remember(shownMedia, sortOption) { MediaDateGrouping.sections(shownMedia, sortOption) }
    val mosaic = rememberMediaMosaicShapes(sections)

    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            try {
                // Load blossom media from local relay
                // A message carries photos and videos only, so a several-at-once pick lists no audio.
                val items = loadItems().let { all -> if (onSelectMany == null) all else all.filter { it.isImage || it.isVideo } }
                withContext(Dispatchers.Main) {
                    blossomMedia = items
                    isLoading = false
                }
            } catch (e: Exception) {
                Log.e("BlossomPicker", "Failed to load media", e)
                withContext(Dispatchers.Main) {
                    unreachable = (e as? com.nostrvault.ui.screens.ServersUnreachable)?.message
                    isLoading = false
                }
            }
        }
    }

    // Opens full height, as on iPhone; swipe down still closes it.
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = WindowBackground
    ) {
        // The grid runs 8 from the edges; the title and filter keep 16.
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight()
                .padding(vertical = 16.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(start = 16.dp, end = 8.dp, bottom = 8.dp),
            ) {
                Text(
                    text = "Pick from your media",
                    fontSize = 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = PrimaryText,
                    modifier = Modifier.weight(1f),
                )
                if (onSelectMany != null) {
                    TextButton(onClick = { onSelectMany(marked) }, enabled = marked.isNotEmpty()) {
                        Text(if (marked.isEmpty()) "Add" else "Add ${marked.size}", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            // The Media tab's filter and sort (iOS: type row + sort menu).
            // Audio has no chip of its own, as on iOS; it shows under All.
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(start = 16.dp, end = 8.dp, bottom = 12.dp),
            ) {
                Box(modifier = Modifier.weight(1f)) {
                    MediaTypeFilterPill(
                        selection = typeSelection,
                        onSelect = onTypeTap,
                        filters = listOfNotNull(
                            MediaTypeFilter.ALL,
                            MediaTypeFilter.PHOTO,
                            MediaTypeFilter.VIDEO,
                            MediaTypeFilter.GIF,
                            MediaTypeFilter.AUDIO.takeIf { onSelectMany == null },
                        ),
                    )
                }
                Box {
                    IconButton(onClick = { showSortMenu = true }, modifier = Modifier.size(44.dp)) {
                        Icon(
                            imageVector = Icons.Filled.SwapVert,
                            contentDescription = "Sort by: ${sortOption.label}",
                            tint = colors.primary,
                            modifier = Modifier.size(24.dp),
                        )
                    }
                    DropdownMenu(expanded = showSortMenu, onDismissRequest = { showSortMenu = false }) {
                        for (option in MediaSortOption.entries) {
                            DropdownMenuItem(
                                text = { Text(option.label) },
                                leadingIcon = {
                                    if (option == sortOption) {
                                        Icon(
                                            Icons.Filled.Check,
                                            contentDescription = "Selected",
                                            tint = colors.primary,
                                            modifier = Modifier.size(20.dp),
                                        )
                                    } else {
                                        Spacer(Modifier.size(20.dp))
                                    }
                                },
                                onClick = {
                                    showSortMenu = false
                                    sortOption = option
                                    sortPrefs.edit().putString(MediaSortOption.STORAGE_KEY, option.key).apply()
                                },
                            )
                        }
                    }
                }
            }

            if (isLoading) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(200.dp),
                    contentAlignment = Alignment.Center
                ) {
                    CircularProgressIndicator(color = colors.primary)
                }
            } else if (shownMedia.isEmpty()) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(200.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = unreachable ?: if (blossomMedia.isEmpty()) "No media on your media servers" else "Nothing of this type",
                        color = SecondaryText,
                        fontSize = 14.sp
                    )
                }
            } else {
                // The Vault › Media mosaic itself (MediaMosaicGrid.kt): the same
                // tile shapes, video frames, spacing and pinned date headings.
                MediaMosaicGrid(
                    state = rememberLazyStaggeredGridState(),
                    mosaic = mosaic,
                    contentPadding = PaddingValues(start = 2.dp, end = 2.dp, bottom = 8.dp),
                    pinnedTop = 0.dp,
                    // The rest of the sheet, which opens full height as on iPhone.
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                ) { _, item ->
                    MediaMosaicTile(
                        item = item,
                        mosaic = mosaic,
                        moderationTarget = null,
                        onTap = {
                            if (onSelectMany == null) onSelect(item)
                            else marked = BlossomPickMarks.toggle(marked, item, maxSelection)
                        },
                        onLongPress = {
                            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            clipboard.setPrimaryClip(ClipData.newPlainText("Blossom URL", item.displayUrl))
                            lane.showFeedback("Link copied", NostrVaultIcons.LinkIcon)
                        },
                    ) {
                        val place = marked.indexOfFirst { it.sha256 == item.sha256 }
                        if (place >= 0) BlossomPickMark(place + 1, Modifier.align(Alignment.TopEnd))
                    }
                }
            }

            Spacer(Modifier.height(16.dp))
        }
    }
}

/** Which items a several-at-once pick has marked, in the order tapped. */
internal object BlossomPickMarks {
    /** A tap on [item]: takes its mark off, or marks it last while fewer than [max] are marked. */
    fun toggle(marked: List<BlossomMediaItem>, item: BlossomMediaItem, max: Int): List<BlossomMediaItem> = when {
        marked.any { it.sha256 == item.sha256 } -> marked.filterNot { it.sha256 == item.sha256 }
        marked.size < max -> marked + item
        else -> marked
    }
}

/** The numbered mark on a tile picked for a message: its place in the send order. */
@Composable
private fun BlossomPickMark(number: Int, modifier: Modifier = Modifier) {
    val accent = LocalNostrVaultColors.current.primary
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.padding(6.dp).size(24.dp).clip(androidx.compose.foundation.shape.CircleShape)
            .background(accent).semantics { contentDescription = "Picked, number $number" },
    ) {
        Text(number.toString(), color = OnAccent, fontSize = 13.sp, fontWeight = FontWeight.Bold)
    }
}
