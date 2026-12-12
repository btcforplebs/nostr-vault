package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.rememberLowData
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * A video page reached by swiping, not by a tap (viewer, DiVine). In Low data
 * nothing is read from it until a tap (docs/media-engine-rules.md): no player
 * is built, so nothing buffers. Outside Low data, or on the page that was
 * tapped open, [content] shows at once.
 */
@Composable
fun LowDataVideoGate(key: Any, opened: Boolean, content: @Composable () -> Unit) {
    val lowData = rememberLowData()
    var tapped by remember(key) { mutableStateOf(false) }
    if (!lowData || opened || tapped) {
        content()
        return
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .clickable(onClickLabel = "Play video") { tapped = true },
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(NostrVaultIcons.PlayCircle, contentDescription = "Video", tint = Color.White.copy(alpha = 0.9f), modifier = Modifier.size(56.dp))
            Text("Low Data: tap to load", color = Color.White.copy(alpha = 0.8f), fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
        }
    }
}
