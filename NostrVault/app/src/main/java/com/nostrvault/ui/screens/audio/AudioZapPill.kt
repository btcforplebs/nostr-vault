package com.nostrvault.ui.screens.audio

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bolt
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import com.nostrvault.ui.screens.music.MusicZapViewModel

/**
 * Zaps a person the default amount: the same zap as a profile's Zap pill, to the person, not to a note. Shown only
 * once their key is known and their profile takes zaps. iOS: AudioZapPill.swift.
 */
@Composable
fun AudioZapPill(hex: String, name: String, zapModel: MusicZapViewModel) {
    AssistChip(
        onClick = { zapModel.zap(hex) },
        label = { Text("Zap ${zapModel.defaultZapSats}") },
        leadingIcon = { Icon(Icons.Filled.Bolt, null, tint = Color(0xFFFF9800)) },
        modifier = Modifier.semantics { contentDescription = "Zap $name ${zapModel.defaultZapSats} sats" },
    )
}
