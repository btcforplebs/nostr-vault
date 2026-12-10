package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.key
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import com.nostrvault.data.model.FeedMenuSettings
import com.nostrvault.data.model.FeedMode
import com.nostrvault.ui.navigation.FeedTabPicker
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SeparatorColor
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

// iOS list rows are 44pt; these are 48dp, Android's touch minimum, with
// iOS's icon and text sizes. Stacked full-width rows can't draw at 44 and
// still each own 48 without overlapping their neighbours' targets.
// Hairline separators inset to the text, as iOS.
private val RowHeight = 48.dp
private val SeparatorInset = 2.dp + 44.dp + 24.dp + 12.dp

/**
 * More feeds: every feed, from the feed pickers' last row (iOS #303,
 * FeedMenuEditor). Tap a feed to open it; tap its star to list it in the
 * pickers, at most [FeedMenuSettings.MAX_STARRED]; drag the handle to change
 * the order. Each change is saved as it is made. Any feed can be unstarred,
 * the one on screen too: it stays open and this list still reaches it.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FeedMenuEditor(
    onOpen: (FeedMode) -> Unit,
    onDismiss: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    val order = remember { mutableStateListOf<FeedMode>().apply { addAll(FeedMenuSettings.menuOrder()) } }
    var starred by remember { mutableStateOf(FeedMenuSettings.starred()) }
    // A star past the cap was refused: the note under the list says why.
    var refused by remember { mutableStateOf(false) }
    var dragging by remember { mutableStateOf<FeedMode?>(null) }
    var dragOffset by remember { mutableFloatStateOf(0f) }
    val rowPx = with(LocalDensity.current) { RowHeight.toPx() }

    fun save() {
        FeedMenuSettings.save(order.toList(), starred)
    }

    fun toggleStar(mode: FeedMode) {
        val next = FeedMenuStars.toggle(starred, mode)
        refused = next == null
        if (next != null) {
            starred = next
            save()
        }
    }

    fun move(mode: FeedMode, by: Int): Boolean {
        val from = order.indexOf(mode)
        val to = from + by
        if (from < 0 || to !in order.indices) return false
        order.add(to, order.removeAt(from))
        return true
    }

    // A sheet, as on iOS (FeedView .sheet), not a full-screen page.
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val scope = rememberCoroutineScope()
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = WindowBackground,
        contentColor = PrimaryText,
        shape = RoundedCornerShape(topStart = 16.dp, topEnd = 16.dp),
        dragHandle = null,
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding()) {
            Box(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp)) {
                Text(
                    FeedTabPicker.MORE_LABEL,
                    color = PrimaryText,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.align(Alignment.Center),
                )
                // Slide down first, as a swipe or a tap outside does; leaving
                // the composition at once would cut the sheet off mid-screen.
                TextButton(
                    onClick = { scope.launch { sheetState.hide() }.invokeOnCompletion { onDismiss() } },
                    modifier = Modifier.align(Alignment.CenterEnd),
                ) {
                    Text("Done", color = colors.primaryText, fontWeight = FontWeight.SemiBold)
                }
            }

            Column(
                Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState(), enabled = dragging == null)
                    .padding(horizontal = 16.dp),
            ) {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(SecondaryGroupedBg),
                ) {
                    for ((index, mode) in order.withIndex()) key(mode) {
                        val isLast = index == order.lastIndex
                        val isPinned = mode == FeedMenuSettings.PINNED
                        val isStarred = isPinned || mode in starred
                        val isDragged = dragging == mode
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(RowHeight)
                                .zIndex(if (isDragged) 1f else 0f)
                                .graphicsLayer {
                                    translationY = if (isDragged) dragOffset else 0f
                                    shadowElevation = if (isDragged) 8.dp.toPx() else 0f
                                }
                                .background(SecondaryGroupedBg)
                                .drawBehind {
                                    if (!isLast && !isDragged) {
                                        val y = size.height - 0.5.dp.toPx() / 2
                                        drawLine(SeparatorColor, Offset(SeparatorInset.toPx(), y), Offset(size.width, y), 0.5.dp.toPx())
                                    }
                                }
                                // Slide down first, then open: as Done does.
                                .clickable(onClickLabel = "Open") {
                                    scope.launch { sheetState.hide() }.invokeOnCompletion { onOpen(mode); onDismiss() }
                                }
                                .semantics(mergeDescendants = true) {
                                    contentDescription = mode.displayName
                                    stateDescription = when {
                                        isPinned -> "Always starred"
                                        isStarred -> "Starred"
                                        else -> "Not starred"
                                    }
                                    customActions = listOfNotNull(
                                        if (isPinned) null else CustomAccessibilityAction(if (isStarred) "Unstar" else "Star") { toggleStar(mode); true },
                                        CustomAccessibilityAction("Move up") { move(mode, -1).also { if (it) save() } },
                                        CustomAccessibilityAction("Move down") { move(mode, 1).also { if (it) save() } },
                                    )
                                }
                                .padding(start = 2.dp),
                        ) {
                            // The star takes its own tap; the rest of the row opens the feed.
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(RowHeight - 4.dp, RowHeight)
                                    .then(
                                        // Following's star takes the tap and does nothing, rather
                                        // than letting it through to the row (which opens the feed).
                                        if (isPinned) Modifier.pointerInput(Unit) { detectTapGestures { } }
                                        else Modifier.clickable(onClickLabel = if (isStarred) "Unstar" else "Star") { toggleStar(mode) },
                                    ),
                            ) {
                                Icon(
                                    imageVector = if (isStarred) NostrVaultIcons.StarFill else NostrVaultIcons.StarOutline,
                                    contentDescription = null,
                                    // Following's star can't be turned off: drawn dim, as the old always-shown tick.
                                    tint = if (isStarred && !isPinned) colors.primary else SecondaryText,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                            Box(Modifier.width(24.dp), contentAlignment = Alignment.Center) {
                                Icon(
                                    imageVector = mode.icon,
                                    contentDescription = null,
                                    tint = if (isStarred) colors.primary else SecondaryText,
                                    modifier = Modifier.size(16.dp),
                                )
                            }
                            Spacer(Modifier.width(12.dp))
                            Text(
                                mode.displayName,
                                color = PrimaryText,
                                fontSize = 17.sp,
                                modifier = Modifier.weight(1f),
                            )
                            // The handle takes the drag, so a tap anywhere
                            // else on the row still opens the feed.
                            Box(
                                contentAlignment = Alignment.Center,
                                modifier = Modifier
                                    .size(RowHeight)
                                    // A tap on the handle is not a tap on the
                                    // row: it would open the feed.
                                    .pointerInput(Unit) { detectTapGestures { } }
                                    .pointerInput(mode) {
                                        detectDragGestures(
                                            onDragStart = {
                                                dragging = mode
                                                dragOffset = 0f
                                            },
                                            onDrag = { change, amount ->
                                                change.consume()
                                                dragOffset += amount.y
                                                // Swap with the neighbour once past half its height.
                                                while (dragOffset > rowPx / 2 && move(mode, 1)) dragOffset -= rowPx
                                                while (dragOffset < -rowPx / 2 && move(mode, -1)) dragOffset += rowPx
                                            },
                                            onDragEnd = {
                                                dragging = null
                                                dragOffset = 0f
                                                save()
                                            },
                                            onDragCancel = {
                                                dragging = null
                                                dragOffset = 0f
                                                save()
                                            },
                                        )
                                    },
                            ) {
                                Icon(
                                    imageVector = NostrVaultIcons.DragHandle,
                                    contentDescription = null,
                                    tint = SecondaryText,
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    }
                }

                Text(
                    if (refused) {
                        "You can star up to ${FeedMenuSettings.MAX_STARRED} feeds. Unstar one first."
                    } else {
                        "Starred feeds (up to ${FeedMenuSettings.MAX_STARRED}) are in the feed picker. Following is always starred. Tap a feed to open it. Drag the handle to change the order."
                    },
                    color = if (refused) colors.primary else SecondaryText,
                    fontSize = 13.sp,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )

                val isDefault = order.toList() == FeedMode.entries && starred == FeedMenuSettings.DEFAULT_STARRED.toSet()
                Box(
                    Modifier
                        .padding(top = 16.dp, bottom = 24.dp)
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(SecondaryGroupedBg)
                        .clickable(enabled = !isDefault) {
                            order.clear()
                            order.addAll(FeedMode.entries)
                            starred = FeedMenuSettings.DEFAULT_STARRED.toSet()
                            refused = false
                            save()
                        }
                        .padding(horizontal = 16.dp, vertical = 16.dp),
                ) {
                    Text(
                        "Reset to Default",
                        color = if (isDefault) SecondaryText else colors.primary,
                        fontSize = 16.sp,
                    )
                }
            }
        }
    }
}

/** The star toggle's rule, apart from the sheet so it can be tested. */
internal object FeedMenuStars {
    /**
     * [starred] with [mode] flipped, or null when that would star more than
     * the cap. The home feed's star stays on.
     */
    fun toggle(starred: Set<FeedMode>, mode: FeedMode): Set<FeedMode>? = when {
        mode == FeedMenuSettings.PINNED -> starred + mode
        mode in starred -> starred - mode
        starred.size >= FeedMenuSettings.MAX_STARRED -> null
        else -> starred + mode
    }
}
