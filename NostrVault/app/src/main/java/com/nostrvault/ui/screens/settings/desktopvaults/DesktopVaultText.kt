package com.nostrvault.ui.screens.settings.desktopvaults

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.DesktopMac
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Inventory2
import androidx.compose.ui.graphics.vector.ImageVector
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.DesktopVaultKind

/** Words the Desktop Vaults screens share (iOS `DesktopVaultText.swift`, P4 #2511). */
internal object DesktopVaultText {

    fun icon(kind: DesktopVaultKind): ImageVector = when (kind) {
        DesktopVaultKind.MAC -> Icons.Filled.DesktopMac
        DesktopVaultKind.LINUX -> Icons.Filled.Dns
        DesktopVaultKind.BOX -> Icons.Filled.Inventory2
    }

    fun kindLabel(kind: DesktopVaultKind): String = when (kind) {
        DesktopVaultKind.MAC -> "Mac"
        DesktopVaultKind.LINUX -> "Linux"
        DesktopVaultKind.BOX -> "Box"
    }


    /** §2.2 rule 1: what an HTTPS-only Vault holds. */
    const val WEB_ONLY_NOTE = "At this address it holds your public posts, photos and messages. Drafts and private files need it added as a device."
}
