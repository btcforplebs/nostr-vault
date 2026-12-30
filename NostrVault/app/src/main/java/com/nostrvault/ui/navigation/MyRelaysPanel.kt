package com.nostrvault.ui.navigation

import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.ViewModelStoreOwner
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import androidx.navigation.compose.rememberNavController
import com.nostrvault.relay.RelayDraft
import com.nostrvault.ui.screens.settings.RelayMatrixViewModel
import com.nostrvault.ui.theme.PushNavHost
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * The relay river's My Relays: Settings › Relays itself, with the pages it
 * opens, in a panel over the river as My Web is over the globe. Same pages,
 * same draft, same Save. Leaving with unsaved changes asks first, however it
 * is left. iOS `MyRelaysPanel`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun MyRelaysPanel(onClose: () -> Unit) {
    val navController = rememberNavController()
    val scope = rememberCoroutineScope()
    var leaving by remember { mutableStateOf(false) }
    // The page's own "Discard changes?", asked by its Back.
    var askPage by remember { mutableStateOf<() -> Unit>({}) }

    fun unsaved(): Boolean {
        if (leaving) return false
        // The page made it, so this never makes one.
        val page = runCatching { navController.getBackStackEntry(Screen.Relays.route) }.getOrNull() ?: return false
        val draft = ViewModelProvider(page)[RelayMatrixViewModel::class.java].draft.value
        return draft != null && RelayDraft.changeCount(draft) > 0
    }

    val sheet = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        // A swipe or a tap outside: with changes it stays, back on the Relays page, which asks.
        confirmValueChange = { to ->
            val held = to == SheetValue.Hidden && unsaved()
            if (held) askPage()
            !held
        },
    )
    val close: () -> Unit = {
        leaving = true
        scope.launch { sheet.hide() }.invokeOnCompletion { onClose() }
    }

    // Its pages' view models go when it closes, as they do on leaving Settings › Relays.
    val owner = remember { object : ViewModelStoreOwner { override val viewModelStore = ViewModelStore() } }
    DisposableEffect(owner) { onDispose { owner.viewModelStore.clear() } }

    ModalBottomSheet(
        onDismissRequest = onClose,
        sheetState = sheet,
        containerColor = WindowBackground,
        dragHandle = { BottomSheetDefaults.DragHandle(color = SecondaryText) },
    ) {
        val back = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
        askPage = {
            if (navController.currentDestination?.route == Screen.Relays.route) back?.onBackPressed()
            else navController.popBackStack(Screen.Relays.route, inclusive = false)
        }
        CompositionLocalProvider(LocalViewModelStoreOwner provides owner) {
            // Short of the top, so the river shows it is still there.
            Box(Modifier.fillMaxHeight(0.93f)) {
                PushNavHost(navController, startDestination = Screen.Relays.route) {
                    relaysRoutes(
                        navController,
                        onLeave = { if (navController.previousBackStackEntry == null) close() else navController.popBackStack() },
                    )
                }
            }
        }
    }
}
