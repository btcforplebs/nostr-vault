package com.nostrvault.ui.navigation

import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.composable
import androidx.navigation.navArgument
import com.nostrvault.ui.screens.*

/** The full-screen media viewer, lifted from [NostrVaultNavHost]. */
internal fun NavGraphBuilder.mediaRoutes(
    navController: NavHostController,
) {
    // ── Media viewer ──────────────────────────────────────
    composable(
        route = Screen.MediaViewer.route,
        arguments = listOf(navArgument("index") { type = NavType.IntType }),
    ) { entry ->
        val index = entry.arguments?.getInt("index") ?: 0
        MediaViewerScreen(
            initialIndex = index,
            onBack = { navController.popBackStack() },
            // The swipe-up sheet's row: the viewer goes, the note opens.
            onNoteClick = { id ->
                navController.popBackStack()
                navController.navigate(Screen.NoteDetail.createRoute(id))
            },
        )
    }
}
