package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.RelayPageGroup
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import com.nostrvault.util.CleanMode
import kotlinx.coroutines.launch

/**
 * A group relay's page: banner, picture, name, address and about, who is
 * streaming, your groups there and the others it lists, then the services and
 * special feeds it runs. Opened from the Relay row on a group's page and from
 * "Your group relays" under the Groups list. Everything that is asked of the
 * relay is asked only while this is open (RelayPageReader), without signing in.
 * Apple twin: Views/Groups/GroupRelayView.swift.
 */
@Composable
internal fun GroupRelayScreen(
    relayUrl: String,
    onGroup: (GroupRef) -> Unit,
    /** A special feed opened in the Relays feed: show the Feed tab. */
    onFeedOpened: () -> Unit,
    onBack: () -> Unit,
    viewModel: GroupRelayViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val reader = remember(relayUrl) { viewModel.reader(relayUrl) }
    DisposableEffect(reader) {
        viewModel.start()
        reader.start()
        onDispose { reader.stop() }
    }
    val state by reader.state.collectAsState()
    val pages by viewModel.pages.collectAsState()
    val entries by viewModel.entries.collectAsState()
    val states by viewModel.states.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val web = rememberGroupPageWeb(webFold)
    val info = pages[relayUrl]?.info
    val name = CleanMode.shown(RelayPageStore.name(relayUrl, info))
    val mine = remember(entries, relayUrl) { entries.filter { it.ref.relayUrl == relayUrl } }
    val others = remember(state.groups, mine) { mine.mapTo(HashSet()) { it.ref }.let { own -> state.groups.filter { it.ref !in own } } }

    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val density = LocalDensity.current
    val barBottom = with(density) { WindowInsets.statusBars.getTop(this) + GROUP_PAGE_BAR_HEIGHT.roundToPx() }
    var nameBottom by remember { mutableStateOf(Float.MAX_VALUE) }
    // The items' order below: the header, who is live, the groups, the services.
    val groupsAt = 1 + state.live.size
    val servicesAt = groupsAt + (if (mine.isEmpty()) 0 else mine.size + 1) + (if (others.isEmpty()) 0 else others.size + 1) + 1
    val jump = { item: Int -> scope.launch { list.scrollToItem(item, -barBottom) }; Unit }

    Box(Modifier.fillMaxSize().background(WindowBackground).testTag("group-relay-page")) {
        LazyColumn(
            state = list,
            horizontalAlignment = Alignment.CenterHorizontally,
            contentPadding = PaddingValues(bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 32.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "header") {
                GroupRelayHeader(
                    relayUrl, info, name,
                    groupCount = mine.size + others.size, serviceCount = state.answer?.count ?: 0,
                    onNameBottom = { nameBottom = it }, onGroups = { jump(groupsAt) }, onServices = { jump(servicesAt) },
                )
            }
            items(state.live, key = { "live:" + it.address }) { stream -> PageItem(top = 26) { GroupRelayLiveCard(stream, profiles, web, viewModel) } }
            section("Your groups", mine.map { it.ref }) { ref ->
                // One of yours, from its own chat, which the app reads anyway.
                val entry = mine.first { it.ref == ref }
                GroupRelayGroupCard(GroupsViewModel.displayName(entry, states[ref]), states[ref].asPageGroup(ref), joined = true) { onGroup(ref) }
            }
            section(if (mine.isEmpty()) "Groups here" else "More groups here", others.map { it.ref }) { ref ->
                val group = others.first { it.ref == ref }
                GroupRelayGroupCard(group.info.name, group, joined = false) { onGroup(ref) }
            }
            item(key = "status") {
                val note = when {
                    state.unreachable -> "Couldn't reach this relay."
                    !state.listed -> null
                    mine.isEmpty() && others.isEmpty() -> "This relay doesn't list any groups."
                    else -> return@item Box(Modifier)
                }
                PageItem(top = 26) {
                    if (note != null) Text(note, color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(horizontal = 4.dp))
                    else Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) }
                }
            }
            item(key = "services") {
                PageItem(top = 0) {
                    GroupRelayServicesSection(
                        relayUrl, state.answer, live = state.live.firstOrNull(), onGroups = { jump(groupsAt) },
                        onFeed = { if (viewModel.open(it, relayUrl, name)) onFeedOpened() },
                    )
                }
            }
        }
        val solid = list.firstVisibleItemIndex > 0 || nameBottom < barBottom
        GroupPageTopBar(name, solid, onBack) {
            GroupPageBarButton(NostrVaultIcons.Share, "Share relay", solid) { GroupShare.share(context, relayUrl, "Share relay") }
        }
    }
}

@Composable
private fun PageItem(top: Int, content: @Composable () -> Unit) {
    Box(Modifier.widthIn(max = 680.dp).fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = top.dp)) { content() }
}

/** A heading and its cards; nothing without any. */
private fun LazyListScope.section(title: String, refs: List<GroupRef>, card: @Composable (GroupRef) -> Unit) {
    if (refs.isEmpty()) return
    item(key = title) { PageItem(top = 26) { GroupPageHeading(title, Modifier.padding(horizontal = 4.dp)) } }
    items(refs, key = { "group:" + it.groupId }) { ref -> PageItem(top = 10) { card(ref) } }
}

private fun GroupService.GroupState?.asPageGroup(ref: GroupRef): RelayPageGroup? {
    val info = this?.info ?: return null
    return RelayPageGroup(ref, info, members?.size, live.takeIf { voice?.hasRoom == true }, messages.lastOrNull()?.createdAt.takeIf { RelayPageGroup.isOpen(info) })
}
