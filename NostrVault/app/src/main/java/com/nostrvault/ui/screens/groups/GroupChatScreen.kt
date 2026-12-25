package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.combinedClickable
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupMessage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupReply
import com.nostrvault.ui.components.SwipeToReply
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.data.model.groups.GroupWebFold
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.ChatAttachMenu
import com.nostrvault.ui.screens.dm.DMAttachmentTray
import com.nostrvault.ui.screens.dm.DMMultiAttach
import com.nostrvault.ui.screens.dm.DMPastedImage
import com.nostrvault.ui.components.MessageMentionText
import com.nostrvault.ui.components.ChatMentionStrip
import com.nostrvault.ui.components.WrittenAs
import com.nostrvault.ui.components.MessageMentionQuery
import com.nostrvault.ui.components.ChatMentionTokens
import com.nostrvault.ui.components.hideKeyboardOnDragDown
import androidx.compose.ui.text.TextRange
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import com.nostrvault.ui.components.MessageReactionChipsWithReactors
import com.nostrvault.ui.components.MessageReactMenu
import com.nostrvault.ui.components.reactionDisplayEmoji
import com.nostrvault.data.model.MessageReactions
import com.nostrvault.data.model.ReactionChip
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.ui.theme.WindowBackground
import com.nostrvault.util.RelativeTime
import kotlinx.coroutines.launch

/**
 * A NIP-29 group's chat (groups rebuild D3): its messages, ours still on the
 * way, and a composer. Each bubble of ours says Sending… until the group's
 * relay takes it, and Not sent with the reason, Try again and Remove when it
 * doesn't. Apple twin: Views/Groups/GroupChatView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupChatScreen(
    ref: GroupRef,
    onInfo: () -> Unit,
    onVoiceRoom: () -> Unit,
    onBack: () -> Unit,
    onProfileClick: (String) -> Unit = {},
    viewModel: GroupsViewModel = hiltViewModel(),
    webFold: GroupWebFoldViewModel = hiltViewModel(),
) {
    val entries by viewModel.entries.collectAsState()
    val states by viewModel.states.collectAsState()
    val outgoing by viewModel.outgoing.collectAsState()
    val relayStates by viewModel.relayStates.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val items = GroupsViewModel.chatItems(ref, states, outgoing)
    val state = states[ref]
    val problem = GroupsViewModel.problem(ref, states, relayStates)
    val listed = entries.any { it.ref == ref }
    val reactions = state?.reactions.orEmpty()
    val chips = remember(reactions) { MessageReactions.chipsByTarget(reactions, viewModel.groups.account, ::reactionDisplayEmoji) }
    // A TextFieldState (the only field that takes a pasted photo); its selection tells the @ picker where the caret is.
    val draft = rememberTextFieldState()
    // "@Name" picked into the box -> whose it is; each still in the text becomes nostr:nprofile at Send (ChatMentionTokens).
    val mentionTokens = remember { androidx.compose.runtime.mutableStateMapOf<String, String>() }
    var sending by remember { mutableStateOf(false) }
    var sendError by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    // Admin tools only for someone in the relay-signed 39001 (GroupAdmin).
    val isAdmin = viewModel.canSign && GroupAdminFrames.isAdmin(state?.admins, viewModel.groups.account)
    var deleting by remember { mutableStateOf<GroupMessage?>(null) }
    // The message the next one replies to (GroupReply): long-press Reply or a swipe left sets it.
    var replyingTo by remember { mutableStateOf<GroupMessage?>(null) }
    val listState = rememberLazyListState()
    // Messages from outside your web fold behind Reveal (GroupWebFold), one at a time, while the chat is open.
    val trusted by webFold.trusted.collectAsState()
    val blocked by webFold.blocked.collectAsState()
    val own by webFold.own.collectAsState()
    var revealed by rememberSaveable(ref) { mutableStateOf(setOf<String>()) }
    fun foldOf(m: GroupMessage) = GroupWebFold.fold(m, trusted, blocked, own, revealed)
    val byId = remember(state?.messages) { state?.messages.orEmpty().associateBy { it.id } }
    // The strip on a reply: its parent's author and first line, or "Earlier message" when not loaded.
    // A parent that is still folded is quoted as hidden, never its words.
    fun quote(parentId: String?): Pair<String, String>? = parentId?.let { id ->
        byId[id]?.let { p ->
            val line = if (foldOf(p) == GroupWebFold.Fold.SHOWN) GroupReply.preview(p.content) else GroupWebFold.QUOTE_LINE
            (if (p.isFromMe) "You" else viewModel.memberName(p.senderPubkey, profiles)) to line
        } ?: ("Earlier message" to "Not loaded")
    }
    fun scrollTo(parentId: String?) {
        val i = items.indexOfFirst { it.id == parentId }
        // +1 for the "top" spacer item.
        if (i >= 0) scope.launch { listState.animateScrollToItem(i + 1) }
    }

    LaunchedEffect(Unit) { viewModel.start() }
    GroupChatReading(ref, viewModel.readState)
    // Left, or another account now: the chat closes. Not before the rows first load.
    var wasListed by remember { mutableStateOf(false) }
    LaunchedEffect(listed) { if (listed) wasListed = true else if (wasListed) onBack() }
    FollowNewestGroupMessage(listState, items)
    // The @ strip offers members by name, so their profiles load when the chat opens (item 2).
    val memberKeys = state?.members.orEmpty().map { it.pubkey }
    LaunchedEffect(memberKeys) { if (memberKeys.isNotEmpty()) viewModel.fetchProfiles(memberKeys) }

    // Up to 10 photos, videos and Vault items per message (GroupMediaSender), uploaded when Send is tapped.
    val tray = remember { DMAttachmentTray<GroupMediaSender.Item>(GroupMediaSender::discard) }
    val attachments by tray.items.collectAsState()
    var uploadLine by remember { mutableStateOf<String?>(null) }
    val context = androidx.compose.ui.platform.LocalContext.current
    // A send in progress outlives the screen (Back mid-upload used to cancel it and lose the words); its pasted copies go
    // when it ends.
    val gone = remember { java.util.concurrent.atomic.AtomicBoolean(false) }
    val inFlight = remember { java.util.concurrent.atomic.AtomicBoolean(false) }
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { gone.set(true); if (!inFlight.get()) tray.discardAll() } }
    fun attach(media: List<GroupMediaSender.Item>) {
        if (tray.add(media, nip04 = false) < media.size) sendError = "A message holds at most ${DMMultiAttach.MAX_ITEMS} photos or videos."
    }
    // A photo pasted into the box (text menu, keyboard clipboard) or from the + menu's Paste: a private copy goes in the tray.
    fun pastePhoto(uri: android.net.Uri) {
        scope.launch {
            DMPastedImage.copy(context, uri)?.let { attach(listOf(GroupMediaSender.Item.Picked(it))) }
                ?: run { sendError = "Couldn't read that photo." }
        }
    }

    // Whose words and photos these are (WrittenAs): kept with the draft when a switch comes while the chat is under another page.
    var writtenAs by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(Unit) {
        snapshotFlow { Pair(draft.text.isNotBlank() || attachments.isNotEmpty(), draft.text.length) }.collect { (hasContent, _) ->
            writtenAs = WrittenAs.next(writtenAs, viewModel.groups.account, hasContent)
        }
    }
    // Words that didn't go out after this chat was left come back to the account that wrote them.
    val unsent = GroupUnsentText.peek(viewModel.groups.account, ref)
    LaunchedEffect(unsent) {
        if (unsent != null && draft.text.isEmpty()) {
            val account = viewModel.groups.account
            GroupUnsentText.take(account, ref) ?: return@LaunchedEffect
            draft.setTextAndPlaceCursorAtEnd(unsent.text)
            mentionTokens.putAll(unsent.mentions)
            writtenAs = account
        }
    }

    fun send() {
        val text = draft.text.toString()
        val picked = attachments
        if ((text.isBlank() && picked.isEmpty()) || sending || !viewModel.canSign) return
        val account = writtenAs.ifEmpty { viewModel.groups.account }
        // Written on another account: nothing goes out, and the box keeps it.
        if (!WrittenAs.mayGo(account, viewModel.groups.account)) {
            sendError = WrittenAs.NOT_SENT
            return
        }
        val tokens = mentionTokens.toMap()
        val parent = replyingTo
        val replyTags = parent?.let { GroupReply.tags(it.id, it.senderPubkey, ref.relayUrl, viewModel.groups.account) }.orEmpty()
        replyingTo = null
        // The group's relay goes in each nprofile as its hint, as on web.
        val resolved = ChatMentionTokens.resolve(text, tokens) { com.nostrvault.relay.HavenBridge.encodeNprofile(it, listOf(ref.relayUrl)) }
        draft.clearText()
        mentionTokens.clear()
        tray.clearFailures()
        sendError = null
        sending = true
        inFlight.set(true)
        val appContext = context.applicationContext
        GroupChatSendScope.launch {
            // Every item goes up first; one kind 9 then carries them all. A failure before anything
            // went out gives the words back and keeps the tray; after that the bubble carries it.
            val outcome = GroupMediaSender.send(
                picked, resolved.content,
                upload = {
                    if (viewModel.groups.account != account) throw IllegalStateException(GroupService.ACCOUNT_CHANGED)
                    GroupMediaSender.upload(context, it, viewModel.blossomService)
                },
                onProgress = { uploadLine = it },
            ) { content, imetas ->
                // A mention in a group also tags its person (MessageMentionQuery.groupPTags); each item adds its imeta.
                // Another account by now: never post as it.
                viewModel.groups.sending.send(
                    content, ref, MessageMentionQuery.groupPTags(resolved.content), imetas + replyTags, writtenAs = account,
                )
            }
            inFlight.set(false)
            if (gone.get()) {
                tray.discardAll()
                if (!outcome.sent) GroupUnsentText.keep(account, ref, text, tokens)
                if (!outcome.sent) android.widget.Toast.makeText(appContext, "Your message with photos didn't send.", android.widget.Toast.LENGTH_LONG).show()
                return@launch
            }
            if (outcome.sent) {
                picked.forEach { tray.remove(it.id) }
            } else {
                outcome.failed.forEach { (id, why) -> tray.markFailed(id, why) }
                sendError = outcome.sendError
                if (draft.text.isEmpty()) {
                    draft.setTextAndPlaceCursorAtEnd(text)
                    mentionTokens.putAll(tokens)
                    writtenAs = account
                }
                if (replyingTo == null) replyingTo = parent
            }
            sending = false
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        GroupsViewModel.displayName(ref, entries, states),
                        maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                    )
                },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, "Back", tint = LocalNostrVaultColors.current.primary) }
                },
                actions = {
                    // Join sits beside ⓘ (it replaced the voice bar).
                    GroupVoiceHeaderButton(ref = ref, onOpenRoom = onVoiceRoom)
                    IconButton(onClick = onInfo) { Icon(NostrVaultIcons.Info, "Group info", tint = LocalNostrVaultColors.current.primary) }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).imePadding()) {
            if (problem != null) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().background(WarningYellow.copy(alpha = 0.12f)).padding(horizontal = 16.dp, vertical = 10.dp),
                ) {
                    Icon(NostrVaultIcons.Alert, null, tint = WarningYellow, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.size(8.dp))
                    Text(problem, color = PrimaryText, fontSize = 13.sp)
                }
            }
            // Who is in voice, then who posted in the last 10 minutes (presence option 1): slim rows
            // under the top bar, each shown only when it has someone.
            GroupVoiceStatusRow(ref = ref, onOpenRoom = onVoiceRoom)
            GroupActivityRow(
                messages = state?.messages.orEmpty(),
                me = viewModel.groups.account,
                profiles = profiles,
                onNeedProfiles = { viewModel.fetchProfiles(it) },
                groupPicture = state?.info?.pictureUrl,
                trusted = trusted,
                blocked = blocked,
                own = own,
            )
            LazyColumn(
                state = listState,
                verticalArrangement = Arrangement.spacedBy(10.dp),
                // Dragging the chat down lowers the keyboard (item 5).
                modifier = Modifier.weight(1f).fillMaxWidth().hideKeyboardOnDragDown().padding(horizontal = 14.dp),
            ) {
                item(key = "top") { Spacer(Modifier.size(6.dp)) }
                if (items.isEmpty()) {
                    item(key = "empty") {
                        if (state?.loaded != true) {
                            androidx.compose.foundation.layout.Box(Modifier.fillMaxWidth().padding(top = 40.dp), contentAlignment = Alignment.Center) {
                                CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
                            }
                        } else {
                            Text(
                                "No messages yet. Say hello.", color = SecondaryText, fontSize = 14.sp,
                                textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 40.dp),
                            )
                        }
                    }
                }
                items(items, key = { it.id }) { item ->
                    when (item) {
                        is GroupChatItem.Message -> if (foldOf(item.message) != GroupWebFold.Fold.SHOWN) {
                            val m = item.message
                            val held = foldOf(m)
                            val parts = remember(m.content, m.media) { GroupChatMedia.parts(m.content, m.media) }
                            // Only the sender's name is fetched: nothing the message names or shows loads until Reveal.
                            LaunchedEffect(m.id) { viewModel.fetchProfiles(listOf(m.senderPubkey)) }
                            GroupFoldedRow(
                                fold = held,
                                senderName = viewModel.memberName(m.senderPubkey, profiles),
                                label = GroupWebFold.label(held, parts.text.isNotEmpty(), parts.images.size, parts.videos.size),
                                createdAt = m.createdAt,
                                onReveal = { revealed = revealed + m.id },
                            )
                        } else {
                            val m = item.message
                            // The sender and anyone the message names, so mentions show as names (item 2).
                            LaunchedEffect(m.id) { viewModel.fetchProfiles(GroupChatMedia.profilesFor(m)) }
                            GroupBubble(
                                text = m.content, media = m.media, fromMe = m.isFromMe,
                                sender = if (m.isFromMe) null else m.senderPubkey,
                                senderName = viewModel.memberName(m.senderPubkey, profiles),
                                profile = profiles[m.senderPubkey], createdAt = m.createdAt, state = null,
                                profiles = profiles, onProfileClick = onProfileClick,
                                chips = chips[m.id].orEmpty(),
                                me = viewModel.groups.account, onNeedProfiles = { viewModel.fetchProfiles(it) },
                                onReact = if (viewModel.canSign) { { content, tag ->
                                    // Same emoji as yours takes it back (kind 5); anything else reacts (kind 7).
                                    val mine = MessageReactions.mine(reactions, m.id, viewModel.groups.account, content, ::reactionDisplayEmoji)
                                    scope.launch {
                                        val why = if (mine != null) viewModel.groups.reacting.remove(ref, mine)
                                            else viewModel.groups.reacting.react(ref, m, content, tag)
                                        if (why != null) sendError = why
                                    }
                                } } else null,
                                onDelete = if (isAdmin) { { deleting = m } } else null,
                                quote = quote(m.replyTo),
                                onQuote = { scrollTo(m.replyTo) },
                                onReply = if (viewModel.canSign) { { replyingTo = m } } else null,
                            )
                        }
                        is GroupChatItem.Outgoing -> {
                            val o = item.item
                            GroupBubble(
                                text = o.text, fromMe = true, sender = null, senderName = "", profile = null,
                                createdAt = o.createdAt, state = o.state,
                                profiles = profiles, onProfileClick = onProfileClick,
                                onRetry = { viewModel.groups.sending.retry(o.id) },
                                onRemove = { viewModel.groups.sending.discard(o.id) },
                                quote = quote(GroupReply.parentId(o.extraTags)),
                                onQuote = { scrollTo(GroupReply.parentId(o.extraTags)) },
                            )
                        }
                    }
                }
                item(key = "bottom") { Spacer(Modifier.size(6.dp)) }
            }
            // @ names a member of this group (MessageMentionQuery).
            if (viewModel.canSign) ChatMentionStrip(
                text = draft.text.toString(),
                caret = draft.selection.end,
                members = state?.members.orEmpty().map { it.pubkey } + items.mapNotNull { (it as? GroupChatItem.Message)?.message?.senderPubkey },
                profiles = profiles,
                me = viewModel.groups.account,
                onPick = { active, pubkey ->
                    val token = ChatMentionTokens.token(ChatMentionTokens.nameOf(pubkey, profiles[pubkey]), pubkey, mentionTokens)
                    val (text, caret) = ChatMentionTokens.insert(draft.text.toString(), active, token)
                    mentionTokens[token] = pubkey
                    draft.edit { replace(0, length, text); selection = TextRange(caret) }
                },
                modifier = Modifier.background(WindowBackground),
            )
            replyingTo?.let { p ->
                if (viewModel.canSign) GroupReplyBar(
                    name = if (p.isFromMe) "yourself" else viewModel.memberName(p.senderPubkey, profiles),
                    line = GroupReply.preview(p.content),
                    onCancel = { replyingTo = null },
                    modifier = Modifier.background(WindowBackground).padding(horizontal = 14.dp),
                )
            }
            GroupComposer(
                draft = draft,
                onPasteImage = { uri -> if (!sending) pastePhoto(uri) },
                canSign = viewModel.canSign,
                canSend = viewModel.canSign && !sending && (draft.text.isNotBlank() || attachments.isNotEmpty()),
                error = sendError,
                onSend = ::send,
                status = uploadLine,
                tray = { if (attachments.isNotEmpty()) GroupComposerTray(attachments, sending, tray::remove) },
                attach = {
                    ChatAttachMenu(
                        room = tray.room(nip04 = false),
                        enabled = !sending,
                        onPicked = { uris -> attach(uris.map { GroupMediaSender.Item.Picked(it) }) },
                        onVault = { items -> attach(items.map { GroupMediaSender.Item.Hosted(it) }) },
                        loadVaultItems = viewModel::loadVaultMedia,
                        onPaste = ::pastePhoto,
                        onNoClipboardPhoto = { sendError = "There's no photo on the clipboard." },
                    )
                },
            )
        }
    }
    deleting?.let { m ->
        GroupDeleteMessageDialog(
            preview = m.content,
            onConfirm = {
                deleting = null
                scope.launch { viewModel.groups.admin.deleteMessage(ref, m.id)?.let { sendError = it } }
            },
            onDismiss = { deleting = null },
        )
    }
}

/** A chat bubble in the DM bubble's shape and colours, with the sender's name over others' messages. */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun GroupBubble(
    text: String,
    /** The message's `imeta` photos and videos (GroupImeta); none for ours still on the way. */
    media: List<com.nostrvault.data.model.groups.GroupImeta> = emptyList(),
    fromMe: Boolean,
    sender: String?,
    senderName: String,
    profile: FeedProfile?,
    createdAt: Long,
    state: GroupSend.State?,
    onRetry: (() -> Unit)? = null,
    onRemove: (() -> Unit)? = null,
    profiles: Map<String, FeedProfile> = emptyMap(),
    onProfileClick: (String) -> Unit = {},
    chips: List<ReactionChip> = emptyList(),
    /** You, so the who-reacted sheet lists you as "You"; and its name loader. */
    me: String = "",
    onNeedProfiles: (List<String>) -> Unit = {},
    /** Reacts with (content, NIP-30 tag), or takes yours back; null for a message not sent yet. */
    onReact: ((String, List<String>?) -> Unit)? = null,
    /** A group admin's "Delete for everyone" (9005); null for everyone else. */
    onDelete: (() -> Unit)? = null,
    /** The parent's author and first line when this is a reply (GroupReply), and a tap on it. */
    quote: Pair<String, String>? = null,
    onQuote: () -> Unit = {},
    /** Reply to it: the long-press Reply and a swipe left; null for one not sent yet or a read-only account. */
    onReply: (() -> Unit)? = null,
) {
    val colors = LocalNostrVaultColors.current
    var menuOpen by remember { mutableStateOf(false) }
    SwipeToReply(onReply = onReply) {
    val shape = if (fromMe) RoundedCornerShape(18.dp, 18.dp, 6.dp, 18.dp) else RoundedCornerShape(18.dp, 18.dp, 18.dp, 6.dp)
    Row(
        verticalAlignment = Alignment.Bottom,
        horizontalArrangement = if (fromMe) Arrangement.End else Arrangement.Start,
        modifier = Modifier.fillMaxWidth(),
    ) {
        if (!fromMe && sender != null) {
            AvatarImage(
                url = profile?.pictureURL, pubkey = sender, size = 28.dp,
                // Tapping the face opens the sender's profile, like the feed.
                modifier = Modifier.clickable(onClickLabel = "Open profile") { onProfileClick(sender) },
                displayName = profile?.bestName,
            )
            Spacer(Modifier.size(8.dp))
        }
        Column(horizontalAlignment = if (fromMe) Alignment.End else Alignment.Start, modifier = Modifier.widthIn(max = 300.dp)) {
            if (!fromMe && sender != null) {
                Text(senderName, color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 6.dp))
            }
            // A photo's or video's link draws as it (step 6, item 1: imeta counts too); the words stay below.
            val parts = remember(text, media) { GroupChatMedia.parts(text, media) }
            if (quote != null) GroupReplyQuote(quote.first, quote.second, fromMe, onTap = onQuote, modifier = Modifier.padding(bottom = 4.dp))
            GroupBubblePhotos(parts.images, Modifier.padding(bottom = 4.dp), videos = parts.videos, media = media)
            val bg = if (fromMe) Modifier.background(Brush.linearGradient(listOf(colors.primary, colors.primary.copy(alpha = 0.85f))), shape)
                else Modifier.background(SecondaryGroupedBg, shape)
            // Known people's mentions are tappable names (MessageMentions). Long press: react or copy.
            if (parts.text.isNotEmpty() || (parts.images.isEmpty() && parts.videos.isEmpty())) MessageMentionText(
                text = parts.text, profiles = profiles, onProfileClick = onProfileClick,
                color = if (fromMe) OnAccent else PrimaryText, fontSize = 15.sp,
                // Ours still on the way (or not sent) is dimmed, as on Apple.
                modifier = Modifier.alpha(if (state == null) 1f else 0.6f).clip(shape)
                    .combinedClickable(onClick = {}, onLongClick = { menuOpen = true })
                    .then(bg)
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            )
            MessageReactMenu(
                expanded = menuOpen,
                onDismiss = { menuOpen = false },
                copyText = parts.text.takeIf { it.isNotEmpty() },
                canReact = onReact != null,
                onPick = { content, tag -> onReact?.invoke(content, tag) },
                onReply = onReply,
                extra = { if (onDelete != null) GroupDeleteMenuItem { menuOpen = false; onDelete() } },
            )
            // Reactions sit over the bubble's lower corner; a tap shows who reacted, a long press
            // sends the same, or takes yours back.
            MessageReactionChipsWithReactors(
                chips, me, profiles, onNeedProfiles, onProfileClick,
                onToggle = onReact?.let { react -> { chip -> react(chip.content, MessageReactions.emojiTag(chip)) } },
                modifier = Modifier.offset(y = (-6).dp).padding(horizontal = 8.dp),
            )
            BubbleStatus(state, createdAt, onRetry, onRemove)
        }
    }
    }
}

@Composable
private fun BubbleStatus(state: GroupSend.State?, createdAt: Long, onRetry: (() -> Unit)?, onRemove: (() -> Unit)?) {
    val accent = LocalNostrVaultColors.current.primary
    when (state) {
        GroupSend.State.Sending -> Text("Sending…", color = SecondaryText.copy(alpha = 0.7f), fontSize = 11.sp, modifier = Modifier.padding(horizontal = 6.dp))
        is GroupSend.State.Failed -> Column(horizontalAlignment = Alignment.End, modifier = Modifier.padding(horizontal = 6.dp)) {
            Text("Not sent · ${state.reason}", color = ErrorRed, fontSize = 11.sp, textAlign = TextAlign.End)
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                if (onRetry != null) Text("Try again", color = accent, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable(onClick = onRetry).padding(vertical = 4.dp))
                if (onRemove != null) Text("Remove", color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable(onClick = onRemove).padding(vertical = 4.dp))
            }
        }
        else -> Text(RelativeTime.abbreviated(createdAt, System.currentTimeMillis() / 1000), color = SecondaryText.copy(alpha = 0.7f),
            fontSize = 11.sp, modifier = Modifier.padding(horizontal = 6.dp))
    }
}

/** Group sends with photos run here, not in the screen's scope, so leaving the chat doesn't cancel an upload half way. */
private val GroupChatSendScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Main.immediate)
