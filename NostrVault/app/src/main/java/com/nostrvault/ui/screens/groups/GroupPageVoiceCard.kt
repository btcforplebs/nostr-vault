package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.GroupVoiceService
import com.nostrvault.ui.components.LiveCountPill
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * "In voice now" on a group's page: who is in the voice room, and Join for
 * members. Nothing while the room is empty. Faces of people outside your web
 * show the group's picture, as in the chat's strip.
 * Apple twin: Views/Groups/GroupPageVoiceCard.swift.
 */
@Composable
internal fun GroupPageVoiceCard(
    ref: GroupRef,
    state: GroupService.GroupState?,
    isMember: Boolean,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    nameOf: (String) -> String,
    onOpenRoom: () -> Unit,
    onProfile: (String) -> Unit,
    voice: GroupVoiceViewModel = hiltViewModel(),
) {
    val voiceState by voice.state.collectAsState()
    // In the room, LiveKit knows first; the 39004 can lag a few seconds.
    val inRoom = (voiceState as? GroupVoiceService.State.InRoom)?.takeIf { voiceState.ref == ref }
    val people = (inRoom?.people?.mapNotNull { it.pubkey } ?: state?.live.orEmpty().takeIf { state?.voice?.hasRoom == true }.orEmpty()).distinct()
    if (people.isEmpty()) return
    LaunchedEffect(people) { voice.fetchProfiles(people) }
    GroupPageCard {
        Column(Modifier.padding(14.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.heightIn(min = 34.dp)) {
                Text(
                    if (inRoom != null) "You're in voice" else "In voice now", color = PrimaryText, fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() },
                )
                LiveCountPill(people.size, Modifier.padding(start = 8.dp))
                Spacer(Modifier.weight(1f))
                if (isMember) GroupVoiceHeaderButton(ref, onOpenRoom)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(top = 10.dp).horizontalScroll(rememberScrollState())) {
                people.forEach { pk ->
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        modifier = Modifier.width(58.dp).clickable(onClickLabel = "Open profile") { onProfile(pk) },
                    ) {
                        if (web.showsFace(pk)) GroupPageFace(pk, 48.dp, profiles, web) else GroupPicture(state?.info?.pictureUrl, 48.dp)
                        Text(nameOf(pk), color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 5.dp))
                    }
                }
            }
        }
    }
}
