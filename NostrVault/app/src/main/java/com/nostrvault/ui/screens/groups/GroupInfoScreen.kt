package com.nostrvault.ui.screens.groups

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.ui.theme.WindowBackground
import com.nostrvault.util.CleanMode

/** What is open over a group's page, inside it: its own Back returns to the page. */
private enum class GroupSubPage { NONE, PEOPLE, MEDIA, SETTINGS }

/**
 * A group's page: banner, picture, name and about, Join or Open chat, who is
 * in voice, then recent activity, photos and videos, links and people. For any
 * group, joined or not, and every way to one ends here: a link, a Requested
 * row, a group's picture in the Groups list, or the ⓘ in its chat.
 *
 * Opening it publishes nothing and signs in to nothing: the Join tap is the
 * consent. A private group you're not in shows only its public details, and
 * the chat of one you haven't joined is read only while this is open
 * (GroupService.preview). Everything you can change is behind ⋯
 * ([GroupManageView]). Apple twin: Views/Groups/GroupInfoView.swift.
 */
@Composable
fun GroupInfoScreen(
    ref: GroupRef,
    /** The invite code the link carried. */
    initialCode: String? = null,
    /** Open chat, and a join that let you in. */
    onOpenChat: () -> Unit,
    /** Left (or removed here): back out past the chat too. */
    onLeft: () -> Unit,
    onBack: () -> Unit,
    /** An admin's Edit group. */
    onEdit: () -> Unit,
    onVoiceRoom: () -> Unit,
    onProfileClick: (String) -> Unit,
    /** Its relay's page. */
    onRelay: () -> Unit,
    viewModel: GroupsViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val entries by viewModel.entries.collectAsState()
    val states by viewModel.states.collectAsState()
    val relayStates by viewModel.relayStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val follows by viewModel.follows.collectAsState()
    val account by viewModel.account.collectAsState()
    val web = rememberGroupPageWeb(webFold)
    val state = states[ref]
    val isMember = entries.any { it.ref == ref }
    val isLocked = GroupPage.isLocked(isMember, state?.info?.isPrivate == true)
    val isAdmin = viewModel.canSign && GroupAdminFrames.isAdmin(state?.admins, viewModel.groups.account)
    val name = GroupsViewModel.displayName(ref, entries, states)
    val nameOf = { pk: String -> CleanMode.shown(viewModel.memberName(pk, profiles)) }
    /** Messages opened with Reveal, for as long as the page is open. */
    var revealed by rememberSaveable(ref) { mutableStateOf(setOf<String>()) }
    var sub by rememberSaveable { mutableStateOf(GroupSubPage.NONE) }
    val content = rememberGroupPageContent(state?.messages.orEmpty(), web, revealed)
    val people = remember(state?.admins, state?.members, follows, account) { GroupPage.people(state?.admins, state?.members, follows - account) }

    DisposableEffect(ref) {
        viewModel.start()
        val release = viewModel.groups.preview(ref)
        onDispose { release() }
    }
    // Another account has other groups: the page closes.
    val openedAs = rememberSaveable { account }
    LaunchedEffect(account) { if (account != openedAs) onBack() }
    BackHandler(enabled = sub != GroupSubPage.NONE) { sub = GroupSubPage.NONE }

    val scroll = rememberScrollState()
    when (sub) {
        GroupSubPage.PEOPLE -> GroupPeopleView(ref, people, state, isAdmin, profiles, web, viewModel, onProfileClick) { sub = GroupSubPage.NONE }
        GroupSubPage.MEDIA -> GroupPageMediaView(content?.media.orEmpty(), nameOf) { sub = GroupSubPage.NONE }
        GroupSubPage.SETTINGS -> GroupManageView(ref, name, state, isAdmin, profiles, viewModel, onEdit, onLeft) { sub = GroupSubPage.NONE }
        GroupSubPage.NONE -> Box(Modifier.fillMaxSize().background(WindowBackground).testTag("group-page")) {
            // A relay that keeps its chat for members isn't a fault on the page of a group you haven't joined.
            val problem = if (!isMember && state?.problem != null && state.chatProblem) null else GroupsViewModel.problem(ref, states, relayStates)
            var nameBottom by remember { mutableStateOf(Float.MAX_VALUE) }
            val density = LocalDensity.current
            val barBottom = with(density) { WindowInsets.statusBars.getTop(this) + GROUP_PAGE_BAR_HEIGHT.toPx() }
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                modifier = Modifier.fillMaxSize().imePadding().verticalScroll(scroll).navigationBarsPadding(),
            ) {
                GroupPageHeader(name, state, isMember, isLocked, problem != null, profiles, web, viewModel) { nameBottom = it }
                Column(
                    verticalArrangement = Arrangement.spacedBy(26.dp),
                    modifier = Modifier.widthIn(max = 680.dp).fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 16.dp, bottom = 32.dp),
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
                        if (problem != null) Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(NostrVaultIcons.Alert, null, tint = WarningYellow, modifier = Modifier.size(16.dp))
                            Text(problem, color = PrimaryText, fontSize = 14.sp, modifier = Modifier.padding(start = 8.dp))
                        }
                        GroupPageActions(ref, name, state, isMember, initialCode, viewModel, onOpenChat)
                    }
                    if (isLocked) {
                        LockedCard()
                    } else if (isMember || state?.info != null) {
                        GroupPageVoiceCard(ref, state, isMember, profiles, web, nameOf, onVoiceRoom, onProfileClick)
                        GroupPageActivitySection(content, state, isMember, profiles, web, viewModel, onOpenChat) { held -> revealed = revealed + held.map { it.id } }
                        GroupPageMediaSection(content?.media.orEmpty(), nameOf) { sub = GroupSubPage.MEDIA }
                        GroupPageLinksSection(content?.links.orEmpty(), nameOf, viewModel::fetchProfiles)
                        GroupPagePeopleSection(people, state, profiles, web, viewModel, onProfileClick) { sub = GroupSubPage.PEOPLE }
                    }
                    GroupPageRelayCard(ref, viewModel, onRelay)
                }
            }
            val solid = nameBottom < barBottom
            GroupPageTopBar(CleanMode.shown(name), solid, onBack) {
                if (isMember) GroupPageBarButton(NostrVaultIcons.More, "Group settings", solid) { sub = GroupSubPage.SETTINGS }
                else ShareMenu(ref, name, solid, viewModel)
            }
        }
    }
}

/** ⋯ on the page of a group you haven't joined: share it, or copy its link. */
@Composable
private fun ShareMenu(ref: GroupRef, name: String, solid: Boolean, viewModel: GroupsViewModel) {
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    Box {
        GroupPageBarButton(NostrVaultIcons.More, "More", solid) { open = true }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(
                text = { Text("Share group") }, leadingIcon = { Icon(NostrVaultIcons.Share, null, Modifier.size(18.dp)) },
                onClick = { open = false; GroupShare.share(context, GroupShare.text(ref, name, viewModel)) },
            )
            DropdownMenuItem(
                text = { Text("Copy group link") }, leadingIcon = { Icon(NostrVaultIcons.Copy, null, Modifier.size(18.dp)) },
                onClick = { open = false; GroupShare.copy(context, GroupShare.text(ref, name, viewModel)) },
            )
        }
    }
}

/** "Only members can see inside": where a private group's sections would be. */
@Composable
private fun LockedCard() {
    val colors = LocalNostrVaultColors.current
    GroupPageCard {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(7.dp),
            modifier = Modifier.fillMaxWidth().padding(horizontal = 26.dp, vertical = 32.dp),
        ) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.padding(bottom = 9.dp).size(76.dp).background(colors.primary.copy(alpha = 0.14f), CircleShape)) {
                Icon(NostrVaultIcons.Lock, null, tint = colors.primaryText, modifier = Modifier.size(30.dp))
            }
            Text("Only members can see inside", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
            Text(
                "The chat, voice, photos, links and people show up here once you're in.",
                color = SecondaryText, fontSize = 14.sp, textAlign = TextAlign.Center,
            )
        }
    }
}
