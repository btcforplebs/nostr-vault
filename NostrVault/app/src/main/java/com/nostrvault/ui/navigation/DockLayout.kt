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
 * A screen the dock can hold. Links, notifications, back and the hold menus go
 * by [screen]'s route, never by place in the dock, so an edit can't change
 * where they land. [id] is what is saved: never rename one. iOS `DockScreen`.
 */
enum class DockScreen(val id: String, val screen: Screen, val label: String, val icon: ImageVector) {
    FEED("feed", Screen.Feed, "Feed", NostrVaultIcons.TabFeed),
    // Messages in Search's old slot (Logen 2026-12-02): the DM inbox and Requests.
    // Searching everyone is the WoT page's search; your own stuff, the Vault's.
    MESSAGES("messages", Screen.DMInbox, "Messages", NostrVaultIcons.Messages),
    PROFILE("profile", Screen.Profile, "Profile", NostrVaultIcons.Profile),
    // WOT before Vault, as on iOS (#446).
    WOT("wot", Screen.WOT, "WoT", NostrVaultIcons.TabWoT),
    // Media and Relay in one (iOS #443); the route keeps the Relay tab's name,
    // so notification routing still lands here.
    VAULT("vault", Screen.Dashboard, "Vault", NostrVaultIcons.TabVault),
    RELAYS("relays", Screen.RelayRiver, "Relays", Icons.Filled.Water),
    ;

    /** The Profile tab has its own route: [Screen.Profile] is a pushed profile. */
    val route: String get() = if (this == PROFILE) PROFILE_TAB_ROUTE else screen.route
}

/**
 * Which screens sit in the dock, left to right. Always has Vault (Settings
 * lives there), never more than [MAX_SCREENS], never one twice. iOS `DockLayout`.
 */
class DockLayout private constructor(val shown: List<DockScreen>) {
    val saved: String get() = shown.joinToString(",") { it.id }

    /** The screens left out, in their usual order. */
    val hidden: List<DockScreen> get() = DockScreen.entries.filter { it !in shown }
    val isFull: Boolean get() = shown.size >= MAX_SCREENS

    /** The screen the app opens on: Feed, or the dock's first when Feed is out. */
    val start: DockScreen get() = if (DockScreen.FEED in shown) DockScreen.FEED else shown.first()

    /**
     * Settings opens from the Profile page and Profile's hold menu. With Profile
     * out of the dock, the Vault page's menu has App settings instead.
     */
    val needsSettingsInVault: Boolean get() = DockScreen.PROFILE !in shown

    fun adding(screen: DockScreen): DockLayout = if (isFull) this else of(shown + screen)

    fun removing(screen: DockScreen): DockLayout = if (canRemove(screen)) of(shown - screen) else this

    /** [screen] moved [by] places; the same dock when there is no such place. */
    fun moving(screen: DockScreen, by: Int): DockLayout {
        val from = shown.indexOf(screen)
        val to = from + by
        if (from < 0 || to !in shown.indices) return this
        return of(shown.toMutableList().apply { add(to, removeAt(from)) })
    }

    override fun equals(other: Any?): Boolean = other is DockLayout && other.shown == shown
    override fun hashCode(): Int = shown.hashCode()
    override fun toString(): String = "DockLayout($saved)"

    companion object {
        const val MAX_SCREENS = 5
        val STANDARD = DockLayout(
            listOf(DockScreen.FEED, DockScreen.MESSAGES, DockScreen.PROFILE, DockScreen.WOT, DockScreen.VAULT),
        )

        fun canRemove(screen: DockScreen): Boolean = screen != DockScreen.VAULT

        /** Repeats drop out; without Vault, Vault goes last, in the fifth place if need be. */
        fun of(screens: List<DockScreen>): DockLayout {
            var clean = screens.distinct()
            if (DockScreen.VAULT !in clean) clean = clean.take(MAX_SCREENS - 1) + DockScreen.VAULT
            while (clean.size > MAX_SCREENS) clean = clean - clean.last { canRemove(it) }
            return DockLayout(clean)
        }

        /**
         * What was saved; the standard dock when nothing was. Names this app
         * doesn't have (a newer app's screen) are left out.
         */
        fun fromSaved(saved: String?): DockLayout {
            if (saved == null) return STANDARD
            return of(saved.split(",").mapNotNull { id -> DockScreen.entries.firstOrNull { it.id == id } })
        }
    }
}

/**
 * The dock's screens and their order, kept on this device. Nothing is saved
 * until the first edit, so an untouched dock follows the app's standard one.
 * iOS `DockLayoutStore`.
 */
@Stable
class DockLayoutStore internal constructor(
    read: () -> String?,
    /** Null forgets the choice. */
    private val write: (String?) -> Unit,
) {
    var layout by mutableStateOf(DockLayout.fromSaved(read()))
        private set

    fun set(next: DockLayout) {
        if (next == layout) return
        layout = next
        write(next.saved)
    }

    fun reset() {
        layout = DockLayout.STANDARD
        write(null)
    }

    companion object {
        private const val PREFS = "nv_dock"
        private const val KEY = "layout"

        @Volatile private var shared: DockLayoutStore? = null

        fun get(context: Context): DockLayoutStore = shared ?: synchronized(this) {
            shared ?: run {
                val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                DockLayoutStore(
                    read = { prefs.getString(KEY, null) },
                    write = { saved -> prefs.edit().apply { if (saved == null) remove(KEY) else putString(KEY, saved) }.apply() },
                ).also { shared = it }
            }
        }
    }
}
