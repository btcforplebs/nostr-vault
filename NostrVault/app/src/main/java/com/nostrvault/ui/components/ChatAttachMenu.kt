package com.nostrvault.ui.components

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AddCircleOutline
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.screens.BlossomMediaItem
import com.nostrvault.ui.screens.BlossomMediaPickerSheet
import com.nostrvault.ui.screens.dm.DMMultiAttach
import com.nostrvault.ui.screens.dm.clipboardPhoto
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.TertiaryText

/**
 * The + button of a chat composer (group chat fixes, plan §4): one button for everything a message
 * can carry. "Photos & videos" opens the system picker for several at once, in the order picked;
 * "From your Vault" opens the Blossom grid to mark several already-hosted items; "Paste Photo" takes
 * a photo copied in another app. Everything lands on the tray above the box and goes out with Send.
 * Used by the group chat, the DM thread (rooms too) and New Message; live chat keeps its own
 * single-pick menu (LiveChatMediaButton). Apple twin: Views/Components/ChatAttachMenu.swift.
 */
@Composable
internal fun ChatAttachMenu(
    /** How many more the message can take (DMMultiAttach); 0 disables the button. */
    room: Int,
    enabled: Boolean,
    onPicked: (List<Uri>) -> Unit,
    onVault: (List<BlossomMediaItem>) -> Unit,
    loadVaultItems: suspend () -> List<BlossomMediaItem>,
    /** A photo on the clipboard, still to be copied; null hides "Paste Photo". */
    onPaste: ((Uri) -> Unit)? = null,
    onNoClipboardPhoto: () -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = LocalNostrVaultColors.current
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    var vault by remember { mutableStateOf(false) }
    // The picker's own limit is fixed when it is made, so the caller keeps what fits (room).
    val library = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(DMMultiAttach.MAX_ITEMS),
    ) { uris -> if (uris.isNotEmpty()) onPicked(uris) }
    val on = enabled && room > 0

    Box(modifier) {
        IconButton(onClick = { menu = true }, enabled = on, modifier = Modifier.size(44.dp)) {
            Icon(Icons.Filled.AddCircleOutline, "Add photos or videos", tint = if (on) colors.primary else TertiaryText)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(
                text = { Text("Photos & videos") },
                leadingIcon = { Icon(NostrVaultIcons.Media, contentDescription = null) },
                onClick = {
                    menu = false
                    library.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo))
                },
            )
            DropdownMenuItem(
                text = { Text("From your Vault") },
                leadingIcon = { Icon(NostrVaultIcons.Blossom, contentDescription = null) },
                onClick = {
                    menu = false
                    vault = true
                },
            )
            if (onPaste != null) DropdownMenuItem(
                text = { Text("Paste Photo") },
                leadingIcon = { Icon(Icons.Filled.ContentPaste, contentDescription = null) },
                onClick = {
                    menu = false
                    clipboardPhoto(context)?.let(onPaste) ?: onNoClipboardPhoto()
                },
            )
        }
    }
    if (vault) {
        BlossomMediaPickerSheet(
            onDismiss = { vault = false },
            onSelect = {},
            loadItems = loadVaultItems,
            onSelectMany = { items ->
                vault = false
                if (items.isNotEmpty()) onVault(items)
            },
            maxSelection = maxOf(1, room),
        )
    }
}
