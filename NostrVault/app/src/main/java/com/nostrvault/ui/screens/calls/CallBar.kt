package com.nostrvault.ui.screens.calls

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.calls.CallState
import kotlinx.coroutines.delay

/** The bar at the top while a minimised call goes on: who, how long, back to the call, end it. */
@Composable
fun CallBar(state: CallState, profile: FeedProfile?, muted: Boolean, onOpen: () -> Unit, onHangup: () -> Unit, modifier: Modifier = Modifier) {
    val connectedAt by CallOverlayState.connectedAt.collectAsState()
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(state is CallState.Connected) {
        while (state is CallState.Connected) { now = System.currentTimeMillis(); delay(1_000) }
    }
    val status = CallWords.status(state, now, connectedAt?.takeIf { it.first == state.callId }?.second)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier.fillMaxWidth().background(CallGreen).statusBarsPadding()
            .clickable(onClick = onOpen).padding(horizontal = 16.dp, vertical = 6.dp),
    ) {
        Box(Modifier.size(8.dp).background(Color.White, CircleShape))
        Spacer(Modifier.width(8.dp))
        Text(
            listOfNotNull(profile?.bestName ?: state.peer?.take(8), status, "muted".takeIf { muted }).joinToString(" · "),
            color = Color.White, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        TextButton(onClick = onHangup) { Text("End", color = Color.White) }
    }
}
