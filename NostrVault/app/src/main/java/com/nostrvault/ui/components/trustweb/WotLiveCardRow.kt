package com.nostrvault.ui.components

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.data.model.WotLiveSessions
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/** Where [pubkey] is live right now, or null. */
@Composable
internal fun rememberWotLiveSession(pubkey: String): WotLiveSession? {
    val sessions by rememberWotLiveLens().sessions.collectAsState()
    return remember(sessions, pubkey) { WotLiveSessions.of(pubkey, sessions) }
}

/** A stream opens the app's player, or its web page when nothing here can play it; a room its HiveTalk page. */
internal fun openWotLive(context: Context, session: WotLiveSession) {
    if (session.stream != null) LiveStreamRouter.open(session.stream)
    else session.link?.let { NostrWebLinks.open(context, it) }
}

/**
 * The trust card's live line: where they are, and Watch or Join (no in-app join
 * yet: "Work in progress"). iOS `WotLiveCardRow`.
 */
@Composable
internal fun WotLiveCardRow(session: WotLiveSession, pubkey: String) {
    val context = LocalContext.current
    val color = WotLiveLens.color(session.kind)
    val room = session.kind == WotLiveSession.Kind.ROOM
    val button: @Composable () -> Unit = { if (session.stream != null || session.link != null) LiveCardButton(room, color) { openWotLive(context, session) } }
    BoxWithConstraints(Modifier.fillMaxWidth().background(color.copy(alpha = 0.14f), RoundedCornerShape(12.dp)).padding(10.dp)) {
        // A small phone or large text leaves the words no room beside the button: it goes under them.
        val beside = maxWidth - 40.dp - (if (room) 160 else 85).dp * LocalDensity.current.fontScale >= 100.dp * LocalDensity.current.fontScale
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Spacer(Modifier.size(9.dp).background(color, CircleShape))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(WotLiveWords.headline(session, pubkey), color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(WotLiveWords.place(session), color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (room) Text(
                    "Work in progress", color = SecondaryText, fontSize = 10.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.background(SecondaryText.copy(alpha = 0.2f), CircleShape).padding(horizontal = 6.dp, vertical = 2.dp),
                )
                if (!beside) Box(Modifier.padding(top = 6.dp)) { button() }
            }
            if (beside) button()
        }
    }
}

@Composable
private fun LiveCardButton(room: Boolean, color: Color, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
        modifier = Modifier
            .clip(CircleShape)
            .background(color)
            .clickable(role = Role.Button, onClickLabel = if (room) "Open the room on HiveTalk" else "Open the stream", onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 8.dp),
    ) {
        Icon(if (room) NostrVaultIcons.Waveform else Icons.Filled.PlayArrow, null, tint = Color.White, modifier = Modifier.size(15.dp))
        Text(if (room) "Join on HiveTalk" else "Watch", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
