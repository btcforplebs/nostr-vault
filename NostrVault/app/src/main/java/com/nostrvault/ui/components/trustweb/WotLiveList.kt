package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.WotLiveSession
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface1

/** Who on your web is live, streams first. It keeps up while it is open. iOS `WotLiveList`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun WotLiveList(sessions: List<WotLiveSession>, emptyLine: String, onPick: (WotLiveSession) -> Unit, onDismiss: () -> Unit) {
    val profiles by rememberTrustPathServices().nostrService().profiles.collectAsState()
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = Surface1,
        dragHandle = { BottomSheetDefaults.DragHandle(color = SecondaryText) },
    ) {
        LazyColumn(Modifier.fillMaxWidth(), contentPadding = PaddingValues(start = 20.dp, end = 20.dp, bottom = 28.dp)) {
            item { Text("Live now", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold, modifier = Modifier.padding(bottom = 8.dp)) }
            if (sessions.isEmpty()) item { Text(emptyLine, color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(vertical = 16.dp)) }
            items(sessions, key = { it.id }) { WotLiveRow(it, profiles) { onPick(it) } }
        }
    }
}

@Composable
internal fun WotLiveRow(session: WotLiveSession, profiles: Map<String, FeedProfile>, onClick: () -> Unit) {
    val color = WotLiveLens.color(session.kind)
    val room = session.kind == WotLiveSession.Kind.ROOM
    val host = session.members.firstOrNull().orEmpty()
    val who = WotLiveWords.people(session) { profiles[it]?.bestName ?: "npub…${it.takeLast(6)}" }
    val detail = WotLiveWords.detail(session)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(
                enabled = session.stream != null || session.link != null,
                role = Role.Button,
                onClickLabel = if (room) "Open the room on HiveTalk" else "Open the stream",
                onClick = onClick,
            )
            .heightIn(min = 56.dp)
            .padding(vertical = 6.dp),
    ) {
        AvatarImage(
            url = profiles[host]?.pictureURL, pubkey = host, size = 36.dp, displayName = profiles[host]?.bestName,
            modifier = Modifier.wotLiveRing(color), liveRing = false,
        )
        Column(Modifier.weight(1f)) {
            Text(who, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box(
            Modifier.background(color, CircleShape).padding(horizontal = 6.dp, vertical = 2.dp)
                .clearAndSetSemantics { contentDescription = if (room) "Room" else "Live" },
        ) {
            Text(if (room) "ROOM" else "LIVE", color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.ExtraBold, maxLines = 1)
        }
    }
}

/** The list's words, and the trust card's. */
internal object WotLiveWords {
    /** A stream's host; the people you know in a room. A match by a short key prefix only is "Maybe". */
    fun people(session: WotLiveSession, name: (String) -> String): String {
        if (session.kind == WotLiveSession.Kind.STREAM) return session.members.firstOrNull()?.let(name) ?: session.title
        val shown = session.members.take(2)
        val more = if (session.members.size > 2) " +${session.members.size - 2}" else ""
        return (if (shown.any { it in session.unconfirmed }) "Maybe " else "") + shown.joinToString(", ", transform = name) + more
    }

    /** The card's first line. [pubkey] is whose card it is: matched by a short key prefix only, "Maybe". */
    fun headline(session: WotLiveSession, pubkey: String): String = when {
        session.kind == WotLiveSession.Kind.STREAM -> "Live: ${session.title}"
        pubkey in session.unconfirmed -> "Maybe in this room: ${session.title}"
        else -> "In room ${session.title}"
    }

    /** The card's second line. */
    fun place(session: WotLiveSession): String =
        if (session.headcount > 1) "${session.source} · ${session.headcount} here" else session.source

    fun detail(session: WotLiveSession): String =
        if (session.kind == WotLiveSession.Kind.ROOM) "${session.title} · ${session.headcount} here" else session.title
}
