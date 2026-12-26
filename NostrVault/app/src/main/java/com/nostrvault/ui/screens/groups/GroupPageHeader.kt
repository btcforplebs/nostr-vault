package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import com.nostrvault.util.CleanMode

/**
 * The top of a group's page: its banner (or its picture, blurred), picture,
 * name, whether anyone can join, how many are in it, its about, and who you
 * follow in it. Apple twin: Views/Groups/GroupPageHeader.swift.
 */
@Composable
internal fun GroupPageHeader(
    name: String,
    state: GroupService.GroupState?,
    isMember: Boolean,
    /** A private group you're not in: nobody in it is named. */
    isLocked: Boolean,
    /** Its relay can't be reached or refused it: nothing more is coming. */
    failed: Boolean,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    /** The name's bottom edge in the window, in pixels. */
    onNameBottom: (Float) -> Unit,
) {
    val info = state?.info
    val follows by viewModel.follows.collectAsState()
    val inIt = remember(state?.members, follows, isLocked) {
        if (isLocked) emptyList() else GroupPage.people(null, state?.members, follows - viewModel.groups.account).follows.map { it.pubkey }
    }
    Column {
        GroupPageBanner(info?.bannerUrl, info?.pictureUrl)
        Column(Modifier.padding(horizontal = 16.dp)) {
            GroupPagePicture(info?.pictureUrl)
            GroupPageName(CleanMode.shown(name), onNameBottom)
            Facts(state, failed)
            info?.about?.takeIf { it.isNotEmpty() }?.let {
                SelectionContainer(Modifier.padding(top = 10.dp)) { Text(CleanMode.shown(it), color = PrimaryText, fontSize = 15.sp) }
            }
            if (inIt.isNotEmpty()) FollowsRow(inIt, profiles, web, viewModel)
            // Who is in it, against your web; or that the relay hides the list, once it is done answering.
            if (!isMember && (state?.members != null || state?.metadataLoaded == true)) {
                GroupMemberWebWarning(state.members?.map { it.pubkey }, viewModel)
            }
        }
    }
}

/** The page's picture, half over the banner, taking only the room below it. */
@Composable
internal fun GroupPagePicture(url: String?, mark: ImageVector = NostrVaultIcons.Groups) {
    Box(
        Modifier.layout { measurable, constraints ->
            val placed = measurable.measure(constraints)
            val up = 46.dp.roundToPx()
            layout(placed.width, placed.height - up) { placed.place(0, -up) }
        }.background(WindowBackground, CircleShape).padding(3.dp).background(WindowBackground, CircleShape),
    ) { GroupPicture(url, 86.dp, mark) }
}

@Composable
internal fun GroupPageName(name: String, onNameBottom: (Float) -> Unit) {
    Text(
        name, color = PrimaryText, fontSize = 24.sp, fontWeight = FontWeight.Bold,
        modifier = Modifier.padding(top = 8.dp).semantics { heading() }
            .onGloballyPositioned { onNameBottom(it.positionInWindow().y + it.size.height) },
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Facts(state: GroupService.GroupState?, failed: Boolean) {
    val info = state?.info
    val loaded = state?.metadataLoaded == true
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = Modifier.padding(top = 6.dp),
    ) {
        if (info != null) {
            if (info.isClosed) GroupPageFact("Invite only", NostrVaultIcons.Lock) else GroupPageFact("Open", NostrVaultIcons.LockOpen)
            if (info.isPrivate) GroupPageFact("Private", NostrVaultIcons.TrustOff)
        } else if (loaded) {
            Text("The relay didn't send this group's details.", color = SecondaryText, fontSize = 14.sp)
        } else if (!failed) {
            CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
        }
        val members = state?.members
        if (members != null) GroupPageFact(if (members.size == 1) "1 member" else "${members.size} members", NostrVaultIcons.People)
        else if (loaded && info != null) GroupPageFact("Members hidden", NostrVaultIcons.People)
    }
}

@Composable
private fun FollowsRow(follows: List<String>, profiles: Map<String, FeedProfile>, web: GroupPageWeb, viewModel: GroupsViewModel) {
    val faces = follows.take(3)
    LaunchedEffect(faces) { viewModel.fetchProfiles(faces) }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 12.dp)) {
        faces.forEachIndexed { i, pk ->
            Box(Modifier.offset(x = (-9 * i).dp).background(WindowBackground, CircleShape).padding(2.dp)) { GroupPageFace(pk, 28.dp, profiles, web) }
        }
        Text(
            GroupPage.followsLine(follows.take(2).map { CleanMode.shown(viewModel.memberName(it, profiles)) }, follows.size),
            color = SecondaryText, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.offset(x = (-9 * (faces.size - 1)).dp).padding(start = 9.dp),
        )
    }
}
