package com.nostrvault.ui.screens.audio.publish

import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import com.nostrvault.ui.components.DiscardPrompt
import com.nostrvault.ui.components.rememberDiscardGuard
import kotlinx.coroutines.launch

/** [NewSongPage] in its sheet: a swipe, Back, a tap outside or Close asks first once something is filled in. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NewSongSheet(onClose: () -> Unit) {
    val guard = rememberDiscardGuard()
    val scope = rememberCoroutineScope()
    val close by rememberUpdatedState(onClose)
    val sheetState = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        // A swipe or a tap outside: the sheet stays where it is while the question is up.
        confirmValueChange = remember(guard) {
            { to: SheetValue ->
                val held = to == SheetValue.Hidden && guard.changed
                if (held) guard.leave { close() }
                !held
            }
        },
    )
    ModalBottomSheet(
        onDismissRequest = {
            // Back hides the sheet without asking confirmValueChange, so bring it back under the question.
            if (guard.changed) scope.launch { sheetState.show() }
            guard.leave(onClose)
        },
        sheetState = sheetState,
    ) { NewSongPage(guard, onClose = onClose) }
    DiscardPrompt(guard, "song")
}
