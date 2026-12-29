package com.nostrvault.ui.screens.dm

import com.nostrvault.util.RelativeTime
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import com.nostrvault.ui.screens.groups.groupInboxSection
import com.nostrvault.ui.screens.groups.groupRelaysSection
import com.nostrvault.ui.screens.groups.groupsEmptyRow
import com.nostrvault.ui.screens.groups.createGroupRow
import com.nostrvault.ui.screens.groups.joinGroupRow
import com.nostrvault.ui.screens.groups.groupRequestsSection
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.DMConversation
import com.nostrvault.ui.components.ChatOpenAt
import com.nostrvault.service.DMService
import com.nostrvault.service.NostrService
import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.isAmberMode
import com.nostrvault.service.messageRelaysToSignIn
import com.nostrvault.service.signInToChat
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.GlassPill
import com.nostrvault.ui.components.GlassScaffold
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * DM inbox showing all conversations, sorted by most recent message.
 * Port of DMInboxView.swift.
 */

@HiltViewModel
class DMInboxViewModel @Inject constructor(
    private val dmService: DMService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    savedState: SavedStateHandle,
) : ViewModel() {

    /** The inbox: your Web of Trust and anyone you wrote to (DMTrust). */
    val conversations: StateFlow<List<DMConversation>> = dmService.inboxConversations
    /** Everyone else, behind the Requests row. */
    val requests: StateFlow<List<DMConversation>> = dmService.requestConversations
    /** Hidden by a muted word (DMMutes), and whether "N hidden" was tapped to show them. */
    val muted: StateFlow<List<DMConversation>> = dmService.mutedConversations
    val showingMuted: StateFlow<Boolean> = dmService.showMutedConversations
    fun toggleMuted() { dmService.showMutedConversations.value = !dmService.showMutedConversations.value }

    private val _showingRequests = MutableStateFlow(false)
    val showingRequests: StateFlow<Boolean> = _showingRequests.asStateFlow()
    fun showRequests(show: Boolean) { _showingRequests.value = show }
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    /** Number of inbound DMs still awaiting (Amber) decryption. */
    val pendingDecryptCount: StateFlow<Int> = dmService.pendingDecryptCount

    /** True when the signer can't silently decrypt — user must enable Amber's
     *  background/auto signing for this app. */
    val decryptBlocked: StateFlow<Boolean> = dmService.decryptBlocked
    val tooBigForSigner: StateFlow<Int> = dmService.tooBigForSigner
    val setAsideForSigner: StateFlow<Int> = dmService.setAsideForSigner

    /** The phone's /chat relay waits for a login Amber must ask about. */
    val chatSignInWaiting: StateFlow<Boolean> = dmService.chatSignInWaiting
    fun signInToChat() = dmService.signInToChat()

    /** Message relays that hold DMs back until a tap lets the signer sign in. */
    val relaysToSignIn: StateFlow<List<String>> = dmService.messageRelaysToSignIn
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())
    fun signInToRelays(urls: List<String>) = urls.forEach { RelayAuthResponder.signInNow(it) }
    fun usesAmber(): Boolean = dmService.isAmberMode()

    /** Why this account can't use DMs, or null when it can. See DMService.dmUnavailable. */
    val dmUnavailable: StateFlow<String?> = dmService.dmUnavailable

    private val _isLoading = MutableStateFlow(true)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    private val _isRefreshing = MutableStateFlow(false)
    val isRefreshing: StateFlow<Boolean> = _isRefreshing.asStateFlow()

    private val paneSelection = DMPaneSelection(savedState) { configStore.activeAccountHexPubkey.value }
    val paneSelectionChanges: StateFlow<String?> = paneSelection.changes
    val activeAccount: StateFlow<String> = configStore.activeAccountHexPubkey

    init {
        viewModelScope.launch {
            dmService.loadConversations()
            _isLoading.value = false

            // Fetch profiles for all conversation participants
            val pubkeys = DMRoomNames.people((conversations.value + requests.value).map { it.id })
            nostrService.fetchMissingProfiles(pubkeys)
        }
        // Switching back to an account doesn't reopen what it had open.
        viewModelScope.launch {
            configStore.accountSwitches.collect { paneSelection.clear() }
        }
        // While the inbox is open, drain queued (Amber) decrypts as they arrive —
        // this is the only place background DMs get decrypted in Amber mode, so it
        // never hammers the signer when you're elsewhere in the app.
        viewModelScope.launch {
            dmService.decryptPending()
            dmService.pendingDecryptCount.collect { if (it > 0) dmService.decryptPending() }
        }
    }

    fun selectConversation(pubkey: String) = paneSelection.select(pubkey)

    /** Read live, so a pane picked under the previous account never opens under this one. */
    fun selectedConversation(): String? = paneSelection.current()

    /** The conversation's person, or a room's first member (DMRoomNames.face). */
    fun profileFor(id: String): FeedProfile? = profiles.value[DMRoomNames.face(id)]

    /** "Alice, Bob and 2 others" for a room; null for a one-to-one thread. */
    fun roomTitle(id: String): String? = DMRoomNames.title(id, profiles.value)

    fun markAllAsRead() = dmService.markAllAsRead()

    private val _retrying = MutableStateFlow(false)
    /** True while a Retry runs, so the banner holds instead of blinking off (iOS keeps its count). */
    val retrying: StateFlow<Boolean> = _retrying.asStateFlow()

    /** The banner's Retry: one more pass over what the signer couldn't open. */
    fun retryWaitingForSigner() {
        if (_retrying.value) return
        viewModelScope.launch {
            _retrying.value = true
            try { dmService.retryWaitingForSigner() } finally { _retrying.value = false }
        }
    }

    fun refresh() {
        viewModelScope.launch {
            _isRefreshing.value = true
            dmService.refresh()
            kotlinx.coroutines.delay(800)
            // Re-fetch profiles for any newly surfaced conversations.
            nostrService.fetchMissingProfiles(DMRoomNames.people((conversations.value + requests.value).map { it.id }))
            _isRefreshing.value = false
        }
    }
}

/**
 * Phones push the picked conversation full-screen through [onConversationClick];
 * wide screens open it beside the list (iOS DMInboxView), where its header
 * leads to the profile through [onProfileClick].
 */
@Composable
fun DMInboxScreen(
    onConversationClick: (String) -> Unit,
    onNewMessage: () -> Unit = {},
    onProfileClick: (String) -> Unit = {},
    /** NIP-29 groups (groups D3): a group opens full screen, also beside a two-pane list. */
    onGroupClick: (com.nostrvault.data.model.groups.GroupRef) -> Unit = {},
    onJoinGroup: () -> Unit = {},
    onCreateGroup: () -> Unit = {},
    /** A group request waiting for an admin opens its preview (Cancel lives there). */
    onGroupPreview: (com.nostrvault.data.model.groups.GroupRef) -> Unit = {},
    /** A tap on a group's picture opens its page. */
    onGroupPage: (com.nostrvault.data.model.groups.GroupRef) -> Unit = {},
    /** "Your group relays": a relay's page. */
    onGroupRelay: (String) -> Unit = {},
    viewModel: DMInboxViewModel = hiltViewModel(),
) {
    // Both collected so a pick or an account switch recomposes; the value is read live.
    viewModel.paneSelectionChanges.collectAsState().value
    viewModel.activeAccount.collectAsState().value
    val selected = viewModel.selectedConversation()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        if (dmUsesTwoPane(maxWidth)) {
            DMTwoPane(selected = selected, onProfileClick = onProfileClick) { listModifier ->
                DMInboxList(
                    onConversationClick = viewModel::selectConversation,
                    onNewMessage = onNewMessage,
                    onGroupClick = onGroupClick,
                    onJoinGroup = onJoinGroup,
                    onCreateGroup = onCreateGroup,
                    onGroupPreview = onGroupPreview,
                    onGroupPage = onGroupPage,
                    onGroupRelay = onGroupRelay,
                    viewModel = viewModel,
                    selected = selected,
                    modifier = listModifier,
                )
            }
        } else {
            DMInboxList(
                onConversationClick = onConversationClick,
                onNewMessage = onNewMessage,
                onGroupClick = onGroupClick,
                onJoinGroup = onJoinGroup,
                onCreateGroup = onCreateGroup,
                onGroupPreview = onGroupPreview,
                onGroupPage = onGroupPage,
                onGroupRelay = onGroupRelay,
                viewModel = viewModel,
                showChevrons = true,
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DMInboxList(
    onConversationClick: (String) -> Unit,
    onNewMessage: () -> Unit,
    onGroupClick: (com.nostrvault.data.model.groups.GroupRef) -> Unit,
    onJoinGroup: () -> Unit,
    onCreateGroup: () -> Unit,
    onGroupPreview: (com.nostrvault.data.model.groups.GroupRef) -> Unit,
    onGroupPage: (com.nostrvault.data.model.groups.GroupRef) -> Unit,
    onGroupRelay: (String) -> Unit,
    viewModel: DMInboxViewModel,
    selected: String? = null,
    /** iOS list rows push a thread and show a chevron; the two-pane sidebar doesn't. */
    showChevrons: Boolean = false,
    modifier: Modifier = Modifier,
) {
    val inbox by viewModel.conversations.collectAsState()
    val requests by viewModel.requests.collectAsState()
    val muted by viewModel.muted.collectAsState()
    val showingMuted by viewModel.showingMuted.collectAsState()
    val showingRequests by viewModel.showingRequests.collectAsState()
    // Back out of Requests once the last one has been answered or blocked.
    val inRequests = showingRequests && requests.isNotEmpty()
    // Search reads both lists, already in memory; nothing leaves the device.
    var searching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val searchingNow = searching && query.isNotBlank()
    val conversations = when {
        searchingNow -> DMInboxSearch.filter(inbox + requests, query, viewModel::profileFor)
        inRequests -> requests
        else -> inbox
    }
    val isRefreshing by viewModel.isRefreshing.collectAsState()
    val pendingDecrypt by viewModel.pendingDecryptCount.collectAsState()
    val decryptBlocked by viewModel.decryptBlocked.collectAsState()
    val tooBig by viewModel.tooBigForSigner.collectAsState()
    val setAside by viewModel.setAsideForSigner.collectAsState()
    val chatSignInWaiting by viewModel.chatSignInWaiting.collectAsState()
    val retrying by viewModel.retrying.collectAsState()
    val relaysToSignIn by viewModel.relaysToSignIn.collectAsState()
    val dmUnavailable by viewModel.dmUnavailable.collectAsState()
    val colors = LocalNostrVaultColors.current
    val groups: com.nostrvault.ui.screens.groups.GroupsViewModel = hiltViewModel()
    // The Groups rows fold a last message from outside your web as the chat does (GroupWebFold, Tron #3280).
    val webFold: com.nostrvault.ui.screens.groups.GroupWebFoldViewModel = hiltViewModel()
    val foldTrusted by webFold.trusted.collectAsState()
    val foldBlocked by webFold.blocked.collectAsState()
    val foldOwn by webFold.own.collectAsState()
    val groupEntries by groups.entries.collectAsState()
    val groupStates by groups.states.collectAsState()
    val groupRelays by groups.relayStates.collectAsState()
    val profiles by groups.profiles.collectAsState()
    val groupRequests by groups.requests.collectAsState()
    val relayPages by groups.groups.relayPages.entries.collectAsState()
    LaunchedEffect(Unit) { groups.start() }
    // Direct | Groups (Logen 0ae266b3): the last tab picked comes back, and a tab with unread shows a dot.
    val context = androidx.compose.ui.platform.LocalContext.current
    val tabPrefs = remember { MessagesTabPrefs(context) }
    var tab by remember { mutableStateOf(tabPrefs.tab) }
    fun pick(next: MessagesTab) { tab = next; tabPrefs.tab = next }
    // Read marks live app-wide (GroupUnread): a group read from a notification is read here too,
    // and the chat on screen reads what arrives while it is open.
    val unreadGroups by groups.unread.collectAsState()
    val mutedGroups by groups.muted.collectAsState()
    val muteSettings by groups.muteSettings.collectAsState()
    val openGroup: (com.nostrvault.data.model.groups.GroupRef) -> Unit = { ref ->
        groups.markRead(ref)
        onGroupClick(ref)
    }
    // A list picked from the Messages tab's swipe-up menu (iOS #3024).
    // It closes the search and its keyboard, so neither DM nor Back to Groups stays filtered.
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    val focus = androidx.compose.ui.platform.LocalFocusManager.current
    // The header's top-left menu lands the same way (Apple #3012).
    val land: (com.nostrvault.ui.navigation.MessagesDockMenu.Pick) -> Unit = { picked ->
        val landing = DMInboxDockLanding.of(picked)
        focus.clearFocus()
        keyboard?.hide()
        searching = landing.searching
        query = landing.query
        viewModel.showRequests(landing.inRequests)
        pick(landing.tab)
        landing.group?.let(openGroup)
    }
    com.nostrvault.ui.navigation.MessagesDockRequestEffect(land)
    val onGroups = tab == MessagesTab.GROUPS && !inRequests
    // Both tabs' search finds joined groups, by name and by the messages already here (GroupSearch).
    val typed = if (searching) query.trim() else ""
    val found = com.nostrvault.ui.screens.groups.groupsFound(typed)
    // Only groups still listed: another account's never show after a switch.
    val groupHits = found.hits.filter { it.entry in groupEntries }.associateBy { it.entry.ref }
    val shownGroups = if (searchingNow) groupHits.values.map { it.entry } else groupEntries
    val groupRows: androidx.compose.foundation.lazy.LazyListScope.() -> Unit = {
        groupInboxSection(
            entries = shownGroups,
            states = groupStates,
            relayStates = groupRelays,
            profiles = profiles,
            memberName = groups::memberName,
            onFetchProfiles = groups::fetchProfiles,
            onGroupClick = { ref ->
                ChatOpenAt.set(ref.toString(), groupHits[ref]?.message?.id?.takeIf { searchingNow })
                openGroup(ref)
            },
            onGroupPicture = onGroupPage,
            unread = unreadGroups,
            muted = mutedGroups,
            muteSettings = muteSettings,
            onSetMute = groups.mute::set,
            foldOf = { m -> com.nostrvault.data.model.groups.GroupWebFold.fold(m, foldTrusted, foldBlocked, foldOwn, emptySet()) },
            hits = groupHits,
        )
    }
    // The last request answered or blocked: Requests closes, so a new one
    // arriving later doesn't throw you back into it (B7).
    LaunchedEffect(showingRequests, requests.isEmpty()) {
        if (showingRequests && requests.isEmpty()) viewModel.showRequests(false)
    }
    // System Back closes Search, then Requests, before it leaves Messages (B10).
    androidx.activity.compose.BackHandler(enabled = DMInboxBack.of(searching, inRequests) != DMInboxBack.LEAVE) {
        when (DMInboxBack.of(searching, inRequests)) {
            DMInboxBack.CLOSE_SEARCH -> { searching = false; query = "" }
            DMInboxBack.CLOSE_REQUESTS -> viewModel.showRequests(false)
            DMInboxBack.LEAVE -> Unit
        }
    }

    GlassScaffold(
        modifier = modifier,
        toolbar = {
            DMInboxToolbar(
                hasRequests = requests.isNotEmpty(),
                requestCount = requests.size,
                inRequests = inRequests,
                searching = searching,
                onToggleRequests = {
                    if (!inRequests) pick(MessagesTab.DIRECT)
                    viewModel.showRequests(!inRequests)
                },
                onToggleSearch = {
                    searching = !searching
                    if (!searching) query = ""
                },
                onMarkAllRead = { viewModel.markAllAsRead() },
                onNewMessage = onNewMessage,
                tabPicker = {
                    MessagesTabPicker(
                        selected = tab,
                        directUnread = MessagesTabUnread.direct(inbox),
                        groupsUnread = com.nostrvault.service.groups.GroupUnread.anyAlerting(unreadGroups, mutedGroups),
                        groups = groupEntries.map {
                            com.nostrvault.ui.navigation.MessagesDockMenu.GroupRow(
                                it.ref,
                                com.nostrvault.ui.screens.groups.GroupsViewModel.displayName(it, groupStates[it.ref]),
                                unread = it.ref in unreadGroups && it.ref !in mutedGroups,
                            )
                        },
                        muted = mutedGroups,
                        onPick = land,
                    )
                },
            )
        },
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            if (searching) DMInboxSearchField(query) { query = it }
            // iOS: messages the signer hasn't opened yet, in a banner above the list.
            // A normal drain shows nothing, as on iOS (the old "Decrypting N" pill is gone on purpose).
            when (DMSignerWaiting.banner(chatSignInWaiting, decryptBlocked || retrying, pendingDecrypt)) {
                DMSignerWaiting.Banner.SIGN_IN -> DMChatSignInBanner(onSignIn = viewModel::signInToChat)
                DMSignerWaiting.Banner.MESSAGES ->
                    DMSignerWaitingBanner(count = pendingDecrypt, amber = viewModel.usesAmber(), onRetry = viewModel::retryWaitingForSigner)
                DMSignerWaiting.Banner.NONE ->
                    if (relaysToSignIn.isNotEmpty()) DMRelaySignInBanner(relaysToSignIn) { viewModel.signInToRelays(relaysToSignIn) }
            }
            if (tooBig > 0) DMTooBigLine(tooBig)
            if (setAside > 0) DMSetAsideLine(setAside, viewModel::retryWaitingForSigner)
            // iOS has no loading state: the list, or its empty state, straight away.
            PullToRefreshBox(
                isRefreshing = isRefreshing,
                onRefresh = viewModel::refresh,
                modifier = Modifier.fillMaxSize(),
            ) {
                val blocked = dmUnavailable
                if (onGroups) {
                    LazyColumn(
                        contentPadding = androidx.compose.foundation.layout.PaddingValues(
                            bottom = com.nostrvault.ui.navigation.FloatingNavBarInset.height.value + 16.dp,
                        ),
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        joinGroupRow(onJoinGroup)
                        createGroupRow(onCreateGroup)
                        if (!searchingNow) groupRequestsSection(groupRequests, groupStates, groups.allowLoopback, onGroupPreview)
                        when {
                            searchingNow && shownGroups.isEmpty() -> if (found.query == typed) groupsEmptyRow("No group names or messages on this phone match \u201C$typed\u201D.")
                            shownGroups.isEmpty() && groupRequests.isNotEmpty() -> Unit
                            shownGroups.isEmpty() -> groupsEmptyRow("No groups yet. Join one with its link, or create one.")
                            else -> groupRows()
                        }
                        if (!searchingNow) groupRelaysSection(groupEntries, relayPages, onGroupRelay)
                    }
                } else if (blocked != null && conversations.isEmpty() && requests.isEmpty() && groupHits.isEmpty()) {
                    // A watch-only account has no key here, so the inbox can
                    // only ever be empty: say that instead of "no messages yet".
                    DMUnavailableNotice(blocked)
                } else if (searchingNow && conversations.isEmpty() && groupHits.isEmpty()) {
                    if (found.query == typed) Text(
                        "No names or messages match \u201C${query.trim()}\u201D.",
                        color = SecondaryText,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth().padding(24.dp),
                    )
                } else if (!searchingNow && conversations.isEmpty() && requests.isEmpty() && muted.isEmpty()) {
                    DMInboxEmptyState()
                } else if (dmInboxOnlyRequests(conversations.isEmpty(), requests.size, inRequests, searchingNow)) {
                    DMRequestsOnlyNotice { viewModel.showRequests(true) }
                } else {
                    // iOS: one grouped surface, no separators between rows.
                    LazyColumn(
                        // Clear of the floating tab bar: Messages is a tab.
                        contentPadding = androidx.compose.foundation.layout.PaddingValues(
                            bottom = com.nostrvault.ui.navigation.FloatingNavBarInset.height.value + 16.dp,
                        ),
                        modifier = Modifier.fillMaxSize(),
                    ) {
                        // Requests opens from the tray in the header (Logen c2bba1de); this heads its list.
                        if (inRequests && !searchingNow) {
                            item(key = "requests-header") { DMRequestsHeader { viewModel.showRequests(false) } }
                        }
                        if (requests.isNotEmpty() && !inRequests && !searchingNow) {
                            item(key = "requests-line") { DMRequestsLine { viewModel.showRequests(true) } }
                        }
                        items(
                            items = conversations,
                            key = { it.id },
                        ) { conversation ->
                            ConversationRow(
                                conversation = conversation,
                                profile = viewModel.profileFor(conversation.id),
                                roomTitle = viewModel.roomTitle(conversation.id),
                                profiles = profiles,
                                isSelected = conversation.id == selected,
                                showChevron = showChevrons,
                                onClick = {
                                    ChatOpenAt.set(conversation.id, if (searchingNow) DMInboxSearch.messageFound(conversation, query) else null)
                                    onConversationClick(conversation.id)
                                },
                            )
                        }
                        if (searchingNow) groupRows()
                        if (muted.isNotEmpty() && !inRequests && !searchingNow) {
                            item(key = "muted-row") { DMMutedRow(muted.size, showingMuted, viewModel::toggleMuted) }
                        }
                    }
                }
            }
        }
    }
}

/**
 * iOS DMInboxView's empty state: the two-bubble glyph on soft rings, centred,
 * and where to start one. Scrollable so pull-to-refresh still works.
 */
@Composable
private fun DMInboxEmptyState() {
    val colors = LocalNostrVaultColors.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
            modifier = Modifier
                .verticalScroll(rememberScrollState())
                .fillMaxWidth()
                .heightIn(min = maxHeight)
                .padding(horizontal = 24.dp)
                .semantics(mergeDescendants = true) {},
        ) {
            Box(contentAlignment = Alignment.Center, modifier = Modifier.size(130.dp)) {
                Box(Modifier.size(130.dp).background(colors.primary.copy(alpha = 0.05f), CircleShape))
                Box(Modifier.size(100.dp).background(colors.primary.copy(alpha = 0.08f), CircleShape))
                Icon(
                    imageVector = NostrVaultIcons.DMs,
                    contentDescription = null,
                    modifier = Modifier
                        .size(36.dp)
                        .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                        .drawWithContent {
                            drawContent()
                            drawRect(
                                Brush.linearGradient(listOf(colors.primary, colors.primaryLight)),
                                blendMode = BlendMode.SrcIn,
                            )
                        },
                )
            }
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = "No Messages Yet",
                    color = PrimaryText,
                    fontSize = 18.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = "Start an encrypted conversation\nwith the compose button above",
                    color = SecondaryText,
                    fontSize = 14.sp,
                    lineHeight = 20.sp,
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

/** The row's last-message line: iOS cuts it at 60 characters and names an empty one. */
internal fun dmPreviewText(content: String?, profiles: Map<String, FeedProfile> = emptyMap()): String {
    val message = com.nostrvault.data.model.MessageLine.of(content.orEmpty(), profiles)
    if (message.isEmpty()) return "No message content"
    return com.nostrvault.util.CleanMode.shown(message).take(60).trim() + if (message.length > 60) "\u2026" else ""
}

@Composable
private fun ConversationRow(
    conversation: DMConversation,
    profile: FeedProfile?,
    onClick: () -> Unit,
    /** A room's members by name (DMRoomNames); null for one person. */
    roomTitle: String? = null,
    /** The names already known, for the people the last message mentions. */
    profiles: Map<String, FeedProfile> = emptyMap(),
    /** The conversation open beside the list on a wide screen. */
    isSelected: Boolean = false,
    showChevron: Boolean = false,
) {
    val colors = LocalNostrVaultColors.current
    val hasUnread = conversation.unreadCount > 0
    // iOS DMInboxView row: on the grouped surface, 52pt avatar with the unread
    // dot punched into its top-right corner, the count capsule beside the
    // preview only past one unread.
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(SecondaryGroupedBg)
            .background(if (isSelected) colors.primary.copy(alpha = 0.14f) else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 18.dp),
    ) {
        Box {
            AvatarImage(
                url = profile?.pictureURL,
                pubkey = DMRoomNames.face(conversation.id),
                size = 52.dp,
                displayName = profile?.bestName,
            )
            if (hasUnread) {
                Box(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .offset(x = 2.dp, y = (-1).dp)
                        .size(14.dp)
                        .background(SecondaryGroupedBg, CircleShape)
                        .padding(2.dp)
                        .background(colors.primary, CircleShape),
                )
            }
        }

        Spacer(Modifier.width(14.dp))

        Column(modifier = Modifier.weight(1f)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = roomTitle ?: profile?.bestName ?: (conversation.id.take(8) + "\u2026"),
                    color = PrimaryText,
                    fontSize = 15.sp,
                    fontWeight = if (hasUnread) FontWeight.Bold else FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = RelativeTime.abbreviated(conversation.lastMessage?.timestamp ?: 0L, System.currentTimeMillis() / 1000),
                    color = if (hasUnread) colors.primary else SecondaryText,
                    fontSize = 12.sp,
                )
            }

            Spacer(Modifier.height(5.dp))

            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = remember(conversation.lastMessage?.content, profiles, com.nostrvault.util.CleanMode.enabled) {
                        dmPreviewText(conversation.lastMessage?.content, profiles)
                    },
                    color = if (hasUnread) PrimaryText.copy(alpha = 0.8f) else SecondaryText,
                    fontSize = 13.sp,
                    fontWeight = if (hasUnread) FontWeight.Medium else FontWeight.Normal,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                if (conversation.unreadCount > 1) {
                    Spacer(Modifier.width(8.dp))
                    Text(
                        // iOS shows the full count.
                        text = conversation.unreadCount.toString(),
                        color = OnAccent,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .background(colors.primary, CircleShape)
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                }
            }
        }
        if (showChevron) {
            Spacer(Modifier.width(8.dp))
            Icon(
                NostrVaultIcons.Navigate,
                contentDescription = null,
                tint = TertiaryText,
                modifier = Modifier.size(18.dp),
            )
        }
    }
}
