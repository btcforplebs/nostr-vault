package com.nostrvault.ui.navigation

import android.os.Bundle
import androidx.compose.runtime.LaunchedEffect
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.composable

/**
 * An old route that now opens another page: it replaces itself on the back stack with [target] (built from its own
 * arguments), so Back leaves the new page as if the old one had never been there. Used for the routes the one
 * Your devices page replaced (settings/mesh*, settings/desktop_vaults*, settings/your_devices), kept for one release.
 */
internal fun NavGraphBuilder.redirect(navController: NavHostController, route: String, target: (Bundle?) -> String) {
    composable(route) { entry ->
        LaunchedEffect(entry) {
            navController.navigate(target(entry.arguments)) {
                popUpTo(entry.destination.id) { inclusive = true }
                launchSingleTop = true
            }
        }
    }
}
