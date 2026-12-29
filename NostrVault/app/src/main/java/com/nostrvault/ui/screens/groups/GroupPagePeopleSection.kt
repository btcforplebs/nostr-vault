package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.util.CleanMode

/**
 * "People" on a group's page: its admins, then members you follow, and See all.
 * Apple twin: Views/Groups/GroupPagePeopleSection.swift.
 */
@Composable
internal fun GroupPagePeopleSection(
    people: GroupPage.People,
    state: GroupService.GroupState?,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    onProfile: (String) -> Unit,
    onSeeAll: () -> Unit,
) {
    val rows = people.admins.map { it to GroupPage.role(it) } + people.follows.take(GroupPage.FOLLOW_ROWS).map { it to "you follow" }
    GroupPageSection("People", more = "See all ${people.count}".takeIf { people.count > 0 }, onMore = onSeeAll) {
        GroupPageCard {
            rows.forEachIndexed { i, (member, note) ->
                if (i > 0) GroupPageDivider()
                GroupPersonRow(member.pubkey, note, profiles, web, viewModel, onProfile)
            }
            if (rows.isEmpty()) GroupPageEmpty(
                when {
                    state?.members == null -> if (state?.metadataLoaded == true) "The relay doesn't show who is in this group." else null
                    people.count == 0 -> "Nobody yet"
                    else -> "Nobody you follow is in it yet."
                },
            )
        }
    }
}

/** One person: face, name, why they are listed, and Remove for an admin. */
@Composable
internal fun GroupPersonRow(
    pubkey: String,
    note: String,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    onProfile: (String) -> Unit,
    onRemove: (() -> Unit)? = null,
) {
    LaunchedEffect(pubkey) { viewModel.fetchProfiles(listOf(pubkey)) }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(onClickLabel = "Open profile") { onProfile(pubkey) }.padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        GroupPageFace(pubkey, 34.dp, profiles, web)
        Text(
            CleanMode.shown(viewModel.memberName(pubkey, profiles)), color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.Medium,
            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 12.dp),
        )
        if (note.isNotEmpty()) Text(note, color = SecondaryText, fontSize = 12.sp, maxLines = 1)
        if (onRemove != null) Text(
            "Remove", color = ErrorRed, fontSize = 13.sp,
            modifier = Modifier.padding(start = 10.dp).clickable(onClick = onRemove).padding(horizontal = 4.dp, vertical = 8.dp),
        )
    }
}
