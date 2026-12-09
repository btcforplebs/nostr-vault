package com.nostrvault.ui.screens.audio

import android.widget.Toast
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AssistChip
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
import com.nostrvault.ui.theme.SecondaryText

/**
 * The Share menu of a Nostr song (Music tab check 2026-12-07, fix 4): Post about this (opens compose with the song,
 * signing accounts only), Share to another app, Copy link and Copy naddr, in Apple's and web's order (UX pass
 * 2026-12-09). [chip] draws it as Now Playing's "Share" chip instead of a row's share button. iOS: NostrSongShareMenu.
 */
@Composable
fun NostrSongMenu(address: String, title: String, artist: String?, onPostAbout: ((String) -> Unit)?, chip: Boolean = false) {
    val context = LocalContext.current
    val canSign = com.nostrvault.ui.components.rememberCanSign()
    var open by remember { mutableStateOf(false) }
    Box {
        if (chip) {
            AssistChip(onClick = { open = true }, label = { Text("Share") }, leadingIcon = { Icon(Icons.Filled.Share, null) })
        } else {
            IconButton(onClick = { open = true }, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Filled.Share, contentDescription = "Share $title", tint = SecondaryText, modifier = Modifier.size(20.dp))
            }
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            if (onPostAbout != null && canSign) DropdownMenuItem(
                text = { Text("Post about this") },
                leadingIcon = { Icon(Icons.Filled.Edit, null) },
                onClick = { open = false; onPostAbout(NostrSongShare.noteText(title, artist, NostrSongShare.naddr(address))) },
            )
            DropdownMenuItem(
                text = { Text("Share") },
                leadingIcon = { Icon(Icons.Filled.Share, null) },
                onClick = { open = false; NostrSongShare.share(context, address, title, artist) },
            )
            DropdownMenuItem(
                text = { Text("Copy link") },
                leadingIcon = { Icon(Icons.Filled.Link, null) },
                onClick = {
                    open = false
                    val copied = NostrSongShare.copyLink(context, address)
                    Toast.makeText(context, if (copied) "Link copied" else "This song has no address", Toast.LENGTH_SHORT).show()
                },
            )
            DropdownMenuItem(
                text = { Text("Copy naddr") },
                leadingIcon = { Icon(Icons.Filled.ContentCopy, null) },
                onClick = {
                    open = false
                    val copied = NostrSongShare.copyNaddr(context, address)
                    Toast.makeText(context, if (copied) "naddr copied" else "This song has no address", Toast.LENGTH_SHORT).show()
                },
            )
        }
    }
}
