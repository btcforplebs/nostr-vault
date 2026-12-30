package com.nostrvault.ui.screens.feed.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupsFeedRoom
import com.nostrvault.ui.components.LiveCountPill
import com.nostrvault.ui.screens.groups.GroupPageCard
import com.nostrvault.ui.screens.groups.GroupPageDivider
import com.nostrvault.ui.screens.groups.GroupPageFace
import com.nostrvault.ui.screens.groups.GroupPageHeading
import com.nostrvault.ui.screens.groups.GroupPageWeb
import com.nostrvault.ui.screens.groups.GroupPicture
import com.nostrvault.ui.screens.groups.GroupVoiceHeaderButton
import com.nostrvault.ui.screens.groups.GroupVoiceViewModel
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.CleanMode

/** The voice rooms of your groups on the chosen relay: who is talking and Join, then the empty rooms. */
@Composable
internal fun GroupsFeedVoice(
    rooms: List<GroupsFeedRoom>, canSign: Boolean, profiles: Map<String, FeedProfile>, web: GroupPageWeb,
    onProfileClick: (String) -> Unit, onOpenRoom: (GroupRef) -> Unit, voice: GroupVoiceViewModel = hiltViewModel(),
) {
    val (live, empty) = remember(rooms) { rooms.partition { it.people.isNotEmpty() } }
    LaunchedEffect(live) { voice.fetchProfiles(live.flatMap { it.people }.distinct()) }
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        for (room in live) GroupPageCard {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 14.dp, top = 8.dp, end = 6.dp)) {
                GroupPicture(room.picture, 32.dp)
                Spacer(Modifier.width(10.dp))
                Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        CleanMode.shown(room.name), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                        overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false).semantics { heading() },
                    )
                    LiveCountPill(room.people.size)
                }
                GroupVoiceHeaderButton(room.ref, onOpenRoom = { onOpenRoom(room.ref) }, viewModel = voice)
            }
            LazyRow(
                contentPadding = androidx.compose.foundation.layout.PaddingValues(start = 10.dp, end = 10.dp, top = 6.dp, bottom = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                items(room.people, key = { it }) { pubkey ->
                    val name = CleanMode.shown(profiles[pubkey]?.bestName ?: (pubkey.take(8) + "…"))
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier.clip(RoundedCornerShape(12.dp)).clickable(onClickLabel = "Open $name's profile") { onProfileClick(pubkey) }
                            .padding(4.dp).width(58.dp),
                    ) {
                        GroupPageFace(pubkey, 48.dp, profiles, web)
                        Text(name, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        if (empty.isNotEmpty()) {
            GroupPageHeading("Empty rooms", Modifier.padding(start = 4.dp, top = if (live.isEmpty()) 0.dp else 8.dp))
            GroupPageCard {
                empty.forEachIndexed { index, room ->
                    if (index > 0) GroupPageDivider()
                    Row(
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 14.dp, vertical = 6.dp),
                    ) {
                        GroupPicture(room.picture, 34.dp)
                        Text(
                            CleanMode.shown(room.name), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.Medium,
                            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                        )
                        // Joins muted, like Join: the microphone is asked for on the first Unmute.
                        FilledTonalButton(
                            onClick = { voice.join(room.ref); onOpenRoom(room.ref) }, enabled = canSign,
                            modifier = Modifier.semantics { contentDescription = "Start talking in ${CleanMode.shown(room.name)}" },
                        ) { Text("Start talking", fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1) }
                    }
                }
            }
        }
    }
}
