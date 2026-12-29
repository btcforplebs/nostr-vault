package com.nostrvault.ui.navigation

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.navigation.NavHostController

/**
 * Shows a dock screen as a tap on its button does. The Feed stays at the
 * bottom of the back stack whether or not it is in the dock: every tab switch
 * is saved and restored over it.
 */
internal fun NavHostController.openDockScreen(screen: DockScreen) {
    navigate(screen.route) {
        popUpTo(Screen.Feed.route) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
}

/** Where back from a dock screen's own page goes when the Feed isn't in the dock. */
internal enum class DockBack { USUAL, TO_START, LEAVE_APP }

/**
 * Back from a tab goes to the Feed under it, then out of the app. With the Feed
 * taken out of the dock, the dock's first screen stands in for it, so back
 * never lands on a screen you took out.
 */
internal fun dockBack(layout: DockLayout, from: DockScreen): DockBack = when {
    layout.start == DockScreen.FEED -> DockBack.USUAL
    layout.start == from -> DockBack.LEAVE_APP
    else -> DockBack.TO_START
}

/** Composed before the screen's own content, so its own back handlers go first. */
@Composable
internal fun DockScreenBack(navController: NavHostController, from: DockScreen) {
    val layout = DockLayoutStore.get(LocalContext.current).layout
    val activity: Activity? = LocalActivity.current
    val back = dockBack(layout, from)
    BackHandler(enabled = back != DockBack.USUAL) {
        if (back == DockBack.LEAVE_APP) activity?.moveTaskToBack(true) else navController.openDockScreen(layout.start)
    }
}

/**
 * Opens the app on the dock's first screen when the Feed isn't in the dock.
 * Once per launch: a rotation or a restored app stays where it was. Composed
 * before the pending link's effect, so a link or a notification still wins.
 */
@Composable
internal fun DockStartEffect(navController: NavHostController, isSetupComplete: Boolean) {
    val context = LocalContext.current
    val opensHere = remember { isSetupComplete }
    var done by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (done) return@LaunchedEffect
        done = true
        val start = DockLayoutStore.get(context).layout.start
        if (opensHere && start != DockScreen.FEED) navController.openDockScreen(start)
    }
}
