package com.nostrvault.ui.navigation

import android.view.View
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.semantics.CustomAccessibilityAction
import com.nostrvault.data.model.VaultMode

/**
 * A dock button with a hold menu: the Feed tab (feeds), the Vault tab (its
 * pages), Messages (itself and your relays), WoT (levels and Search) or the account
 * picture (accounts). The bar's NavTab draws either the same way; this says which
 * [DockHoldMenu] it drives and what a pick does.
 */
internal sealed class TabHold {
    abstract val isOpen: Boolean
    abstract val isPressed: Boolean
    /** What the tab shows now, spoken with it. */
    abstract val shownName: String?
    /** One accessibility action per menu row; [current] is the tab's latest hold. */
    abstract fun actions(current: () -> TabHold?): List<CustomAccessibilityAction>

    class Feed(val onPick: (FeedPick) -> Unit) : TabHold() {
        override val isOpen get() = FeedTabPicker.menu.isOpen
        override val isPressed get() = FeedTabPicker.menu.isPressed
        override val shownName get() = FeedTabPicker.shownMode?.displayName
        override fun actions(current: () -> TabHold?) = FeedTabPicker.rows().map { pick ->
            val name = when (pick) {
                is FeedPick.Feed -> pick.mode.displayName
                FeedPick.More -> FeedTabPicker.MORE_LABEL
            }
            CustomAccessibilityAction(name) { (current() as? Feed)?.onPick?.invoke(pick); true }
        }
    }

    class Vault(val onPick: (VaultMode) -> Unit) : TabHold() {
        override val isOpen get() = VaultTabPicker.menu.isOpen
        override val isPressed get() = VaultTabPicker.menu.isPressed
        override val shownName get() = VaultTabPicker.shownMode?.displayName
        override fun actions(current: () -> TabHold?) =
            VaultTabPicker.menu.listed.ifEmpty { VaultTabPicker.items(zapsOnly = false) }.map { mode ->
                CustomAccessibilityAction(mode.displayName) { (current() as? Vault)?.onPick?.invoke(mode); true }
            }
    }

    /** The Messages tab: Messages or one of your group relays. */
    class Messages(val onPick: (String) -> Unit) : TabHold() {
        override val isOpen get() = MessagesDockPicker.menu.isOpen
        override val isPressed get() = MessagesDockPicker.menu.isPressed
        override val shownName: String? get() = null
        override fun actions(current: () -> TabHold?) =
            MessagesDockPicker.menu.listed.ifEmpty { listOf(MessagesDockMenu.MESSAGES_ID) }.map { id ->
                val name = MessagesDockPicker.titles[id] ?: "Messages"
                CustomAccessibilityAction(name) { (current() as? Messages)?.onPick?.invoke(id); true }
            }
    }

    /** The WoT tab: a level of your web, or Search (#3024's twin). */
    class Wot(private val side: WebSide, val onPick: (String) -> Unit) : TabHold() {
        override val isOpen get() = WotDockPicker.menu.isOpen
        override val isPressed get() = WotDockPicker.menu.isPressed
        /** The river has no levels. */
        override val shownName get() = if (side == WebSide.TRUST) WotDockPicker.shownLayer.title else null
        override fun actions(current: () -> TabHold?) =
            WotDockPicker.menu.listed.ifEmpty { WotDockMenu.items(WotDockMenu.layers(false, emptySet()), null).map { it.id } }.map { id ->
                val name = (WotDockMenu.pick(id) as? WotDockMenu.Pick.Layer)?.layer?.title ?: "Search"
                CustomAccessibilityAction(name) { (current() as? Wot)?.onPick?.invoke(id); true }
            }
    }

    /** The account picture: hold or slide to pick an account, App settings or Mesh settings. */
    class Accounts(val onPick: (String) -> Unit) : TabHold() {
        override val isOpen get() = AccountTabPicker.menu.isOpen
        override val isPressed get() = AccountTabPicker.menu.isPressed
        override val shownName: String? get() = null
        override fun actions(current: () -> TabHold?) = AccountTabPicker.menu.listed.map { id ->
            val name = AccountTabPicker.settingsLabel(id) ?: "Switch to ${id.take(12)}…"
            CustomAccessibilityAction(name) { (current() as? Accounts)?.onPick?.invoke(id); true }
        }
    }
}

/** The hold-drag-release gesture on [hold]'s menu; a pick goes to the tab's latest hold ([current]). */
internal fun Modifier.tabHoldGesture(
    hold: TabHold,
    coordinates: () -> LayoutCoordinates?,
    view: View,
    onTap: () -> Unit,
    current: () -> TabHold?,
): Modifier = when (hold) {
    is TabHold.Feed -> dockHold(FeedTabPicker.menu, coordinates, view, onTap) { pick ->
        (current() as? TabHold.Feed)?.onPick?.invoke(pick)
    }
    is TabHold.Vault -> dockHold(VaultTabPicker.menu, coordinates, view, onTap) { pick ->
        (current() as? TabHold.Vault)?.onPick?.invoke(pick)
    }
    is TabHold.Messages -> dockHold(MessagesDockPicker.menu, coordinates, view, onTap, thumbCentered = true) { id ->
        (current() as? TabHold.Messages)?.onPick?.invoke(id)
    }
    is TabHold.Wot -> dockHold(WotDockPicker.menu, coordinates, view, onTap, thumbCentered = true) { id ->
        (current() as? TabHold.Wot)?.onPick?.invoke(id)
    }
    is TabHold.Accounts -> dockHold(AccountTabPicker.menu, coordinates, view, onTap) { npub ->
        (current() as? TabHold.Accounts)?.onPick?.invoke(npub)
    }
}
