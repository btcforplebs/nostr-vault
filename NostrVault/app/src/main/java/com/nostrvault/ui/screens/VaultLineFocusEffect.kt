package com.nostrvault.ui.screens

import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import com.nostrvault.data.model.VaultActivity
import com.nostrvault.data.model.VaultActivityFocus
import com.nostrvault.ui.navigation.RelayFocus
import com.nostrvault.ui.navigation.VaultLineFocus
import com.nostrvault.ui.navigation.VaultSection
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.filterNotNull

/**
 * A tapped notification's landing on the "Vault" list: its line, scrolled to
 * the middle, outlined for 3 s and marked seen, the others left new; a tap on
 * the line opens the post. With no line after [VaultActivityFocus.LINE_WAIT_TRIES]
 * looks the tap goes on to the relay half's Notes / Likes / Zaps, as before.
 * Port of iOS `focusVaultLine` (#3215).
 *
 * Leaving the list (another half, a note opened) ends the wait with this
 * composition, as iOS's VaultFocusWait does.
 */
@Composable
internal fun VaultLineFocusEffect(
    listState: LazyListState,
    /** Every line the list holds and the Outside your web ones, unfiltered. */
    lines: () -> List<VaultActivity>,
    outsideLines: () -> List<VaultActivity>,
    /** The line ids on screen, in list order. */
    shownIds: () -> List<String>,
    /** Show the list that holds the line: All, or Outside your web. */
    showList: (outside: Boolean) -> Unit,
    onFocus: (String?) -> Unit,
    onSeen: (String) -> Unit,
) {
    val currentLines by rememberUpdatedState(lines)
    val currentOutside by rememberUpdatedState(outsideLines)
    val currentShown by rememberUpdatedState(shownIds)
    val currentShowList by rememberUpdatedState(showList)
    val currentFocus by rememberUpdatedState(onFocus)
    val currentSeen by rememberUpdatedState(onSeen)
    val currentListState by rememberUpdatedState(listState)
    LaunchedEffect(Unit) {
        VaultLineFocus.pending.filterNotNull().collectLatest {
            val request = VaultLineFocus.consume() ?: return@collectLatest
            currentFocus(null)
            val targets = listOfNotNull(request.targetId)
            repeat(VaultActivityFocus.LINE_WAIT_TRIES) {
                val inList = VaultActivityFocus.lineId(currentLines(), request.type, request.eventId, targets)
                val id = inList ?: VaultActivityFocus.lineId(currentOutside(), request.type, request.eventId, targets)
                if (id != null) {
                    currentShowList(inList == null)
                    delay(150) // let the list lay the row out
                    val index = currentShown().indexOf(id)
                    if (index >= 0) {
                        val state = currentListState
                        state.animateScrollToItem(index)
                        val layout = state.layoutInfo
                        layout.visibleItemsInfo.firstOrNull { it.index == index }?.let { item ->
                            val center = (layout.viewportStartOffset + layout.viewportEndOffset) / 2
                            state.animateScrollBy((item.offset + item.size / 2 - center).toFloat())
                        }
                        currentSeen(id)
                        currentFocus(id)
                        delay(3_000)
                        currentFocus(null)
                        return@collectLatest
                    }
                }
                delay(VaultActivityFocus.LINE_WAIT_MS)
            }
            // No line: the relay half lands it on its list (or opens the post).
            VaultSection.show(media = false)
            RelayFocus.request(request)
        }
    }
}
