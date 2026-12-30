package com.nostrvault.ui.navigation

import android.content.Context
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Water
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.vector.ImageVector
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * The WoT tab's two sides: your web of trust, and your relays as a river. A
 * button at the tab's top right flips between them, and the dock's button
 * takes the name and icon of the one showing (Logen 2026-12-29).
 */
enum class WebSide(
    /** What is saved: never rename one. */
    val id: String,
    /** Under the dock's icon. */
    val label: String,
    /** What TalkBack says. */
    val spoken: String,
    val icon: ImageVector,
) {
    TRUST("trust", "WoT", "Web of trust", NostrVaultIcons.TabWoT),
    RELAYS("relays", "WoR", "Web of relays", Icons.Filled.Water),
    ;

    val other: WebSide get() = if (this == TRUST) RELAYS else TRUST
}

/** Which side the WoT tab shows. It stays on the one you left, on this device, over a restart too. */
@Stable
class WebSideStore internal constructor(read: () -> String?, private val write: (String) -> Unit) {
    var side by mutableStateOf(read().let { saved -> WebSide.entries.firstOrNull { it.id == saved } } ?: WebSide.TRUST)
        private set

    fun show(next: WebSide) {
        if (next == side) return
        side = next
        write(next.id)
    }

    /** The button at the tab's top right, and a triple tap on the dock's. */
    fun flip() = show(side.other)

    companion object {
        private const val PREFS = "nv_web_side"
        private const val KEY = "side"

        @Volatile private var shared: WebSideStore? = null

        fun get(context: Context): WebSideStore = shared ?: synchronized(this) {
            shared ?: run {
                val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                WebSideStore(read = { prefs.getString(KEY, null) }, write = { prefs.edit().putString(KEY, it).apply() }).also { shared = it }
            }
        }
    }
}
