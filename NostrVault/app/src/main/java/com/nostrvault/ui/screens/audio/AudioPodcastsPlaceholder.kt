package com.nostrvault.ui.screens.audio

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/** The Podcasts tab until shows and episodes arrive on Android (Audio plan B4-B6). iOS: AudioPodcastsPlaceholder. */
@Composable
fun AudioPodcastsPlaceholder() {
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 60.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(Icons.Filled.Mic, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(32.dp))
        Text("Podcasts are coming soon", color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        Text("Shows from people you follow will appear here.", color = SecondaryText, fontSize = 13.sp, textAlign = TextAlign.Center)
    }
}
