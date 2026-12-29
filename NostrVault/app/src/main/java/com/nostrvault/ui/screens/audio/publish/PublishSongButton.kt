package com.nostrvault.ui.screens.audio.publish

import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue

/** "Publish a song" under the Music tab's Nostr songs (F4 P2-D). Apple twin `PublishSongButton.swift`. */
@Composable
fun PublishSongButton() {
    var open by rememberSaveable { mutableStateOf(false) }
    OutlinedButton(onClick = { open = true }) { Text("Publish a song") }
    if (open) {
        NewSongSheet(onClose = { open = false })
    }
}
