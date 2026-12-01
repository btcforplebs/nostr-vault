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
import com.nostrvault.data.audio.AudioZapItem
import com.nostrvault.ui.screens.music.MusicZapViewModel

/**
 * Zaps an artist, a podcaster or a commenter the default amount: pays the person, and names the song (`a`) or the
 * podcast item (NIP-73 `i`/`k`) it is for (Audio plan B8, [AudioZapItem]). Shown only once their key is known and
 * their profile takes zaps. iOS: AudioZapPill.swift.
 *
 * @param linkedByFeed a podcaster the feed names: read out as "linked by the feed", never verified.
 * @param compact just the bolt and the amount, for a comment row.
 */
@Composable
fun AudioZapPill(
    hex: String,
    name: String,
    zapModel: MusicZapViewModel,
    item: AudioZapItem? = null,
    linkedByFeed: Boolean = false,
    compact: Boolean = false,
) {
    val sats = zapModel.defaultZapSats
    AssistChip(
        onClick = { zapModel.zap(hex, item = item) },
        label = { Text(if (compact) "$sats" else "Zap $sats") },
        leadingIcon = { Icon(Icons.Filled.Bolt, null, tint = Color(0xFFFF9800)) },
        modifier = Modifier.semantics {
            contentDescription = if (linkedByFeed) "Zap $name, podcaster linked by the feed, $sats sats" else "Zap $name $sats sats"
        },
    )
}
