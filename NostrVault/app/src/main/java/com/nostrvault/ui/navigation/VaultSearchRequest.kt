package com.nostrvault.ui.navigation

import androidx.navigation.NavHostController
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * What another page asked the Vault to search for ("3 in your Vault" on the
 * WoT page's search), kept until the Vault tab takes it: the tab may not be
 * built yet when the request is made.
 */
object VaultSearchRequest {
    private val _pending = MutableStateFlow<String?>(null)
    val pending: StateFlow<String?> = _pending

    fun open(query: String) { _pending.value = query }

    /** The query asked for, once. */
    fun take(): String? = _pending.value.also { _pending.value = null }
}

/** Switches to the Vault tab, as the bottom bar does, with its search open on [query]. */
internal fun NavHostController.openVaultSearch(query: String) {
    // Search belongs to the Vault's lists, not Media or Emoji.
    VaultSection.showActivity()
    VaultSearchRequest.open(query)
    navigate(Screen.Dashboard.route) {
        popUpTo(Screen.Feed.route) { saveState = true }
        launchSingleTop = true
        restoreState = true
    }
}
