package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupActivity
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import kotlinx.coroutines.delay

/**
 * "Active recently" in a group's chat (presence option 1): faces and names of who posted in the
 * last 10 minutes, worked out from the messages on screen. Checked again every 30 seconds so
 * people drop off as their last message ages. Shows nothing when nobody has posted lately.
 * Faces of people outside your web show the group's picture ([GroupPresenceFaceRow]).
 */
@Composable
fun GroupActivityRow(
    messages: List<GroupMessage>,
    me: String,
    profiles: Map<String, FeedProfile>,
    onNeedProfiles: (List<String>) -> Unit,
    modifier: Modifier = Modifier,
    /** The group's picture, shown in place of a face outside your web (GroupPresenceFaces). */
    groupPicture: String? = null,
    /** Your web, blocked people and your accounts (GroupWebFoldViewModel). Empty [trusted] = not loaded: no faces. */
    trusted: Set<String> = emptySet(),
    blocked: Set<String> = emptySet(),
    own: Set<String> = emptySet(),
) {
    val now by produceState(System.currentTimeMillis() / 1000) {
        while (true) {
            delay(TICK_MS)
            value = System.currentTimeMillis() / 1000
        }
    }
    val active = remember(messages, now, me) { GroupActivity.activeRecently(messages, now, me) }
    if (active.isEmpty()) return
    LaunchedEffect(active) { onNeedProfiles(active) }
    val names = active.map { profiles[it]?.bestName ?: (it.take(8) + "…") }
    val line = GroupActivity.line(names) ?: return
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Start,
        modifier = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp).semantics { contentDescription = line },
    ) {
        Box(Modifier.size(7.dp).background(SuccessGreen, CircleShape))
        Spacer(Modifier.width(6.dp))
        GroupPresenceFaceRow(active, profiles, groupPicture, trusted, blocked, own)
        Spacer(Modifier.width(6.dp))
        Text(line, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

private const val TICK_MS = 30_000L
