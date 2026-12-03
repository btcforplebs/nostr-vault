package com.nostrvault.ui.screens.dm

import com.nostrvault.util.RelativeTime
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.text.selection.TextSelectionColors
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DMMessage
import com.nostrvault.service.DMService
import com.nostrvault.service.canRetry
import com.nostrvault.service.launchDetached
import com.nostrvault.service.removeUnsent
import com.nostrvault.service.retrySend
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.service.NostrService
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.FullScreenMediaRouter
import com.nostrvault.ui.components.MediaSourceKey
import com.nostrvault.ui.components.MediaZoomSources
import com.nostrvault.ui.components.MessageMentionText
import com.nostrvault.ui.components.ChatMentionStrip
import com.nostrvault.ui.components.MessageReactionChips
import com.nostrvault.ui.components.reactionDisplayEmoji
import com.nostrvault.ui.components.RetryableAsyncImage
import com.nostrvault.ui.components.mediaZoomSource
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.*
import javax.inject.Inject

/**
 * Individual DM conversation thread.
 * Port of DMThreadView.swift.
 */

@HiltViewModel
class DMThreadViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    @ApplicationContext private val context: Context,
    private val dmService: DMService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val blossomService: BlossomService,
    private val notificationManager: com.nostrvault.ui.notification.NotificationManager,
) : ViewModel() {

    val counterpartyPubkey: String = savedStateHandle["pubkey"] ?: ""

    val messages: StateFlow<List<DMMessage>> = dmService.messagesForConversation(counterpartyPubkey)

    /** A conversation with several people (DMRoom): everyone gets each message, and bubbles name their sender. */
    val isRoom: Boolean = com.nostrvault.data.model.DMRoom.isRoom(counterpartyPubkey)

    /** The person, or a room's first member (its picture in the title). */
    val counterpartyProfile: StateFlow<FeedProfile?> = nostrService.profiles
        .map { it[DMRoomNames.face(counterpartyPubkey)] }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    /** The chips on each bubble, by the message's rumor id (DMReactionStore). */
    val reactionChips: StateFlow<Map<String, List<com.nostrvault.data.model.ReactionChip>>> = dmService.reactions.byRoom
        .map { com.nostrvault.data.model.MessageReactions.chipsByTarget(it[counterpartyPubkey].orEmpty(), myPubkey, ::reactionDisplayEmoji) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyMap())

    /** Full profile map, for resolving nostr: mentions inside message bodies. */
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    /** The chat's name for messages about it: the person, or a room's members. */
    private fun chatName(): String = DMRoomNames.title(counterpartyPubkey, nostrService.profiles.value)
        ?: DMRoomNames.name(counterpartyPubkey, nostrService.profiles.value)

    val myPubkey: String get() = configStore.activeAccountHexPubkey.value

    /**
     * The account this thread is open for. Switching account closes it: the
     * draft and photo are dropped and [closedBySwitch] tells the screen to go
     * back, so nothing typed for one account goes out as another (Messages
     * check A5).
     */
    private var openedFor: String = configStore.activeAccountHexPubkey.value
    private val _closedBySwitch = MutableStateFlow(false)
    val closedBySwitch = _closedBySwitch.asStateFlow()

    internal fun onActiveAccount(hex: String) {
        if (hex.isEmpty() || hex == openedFor) return
        if (openedFor.isEmpty()) {
            openedFor = hex // the first account loading, not a switch
            return
        }
        openedFor = hex
        messageField.clearText()
        tray.discardAll()
        _closedBySwitch.value = true
    }

    /** Whether a send begun for [startedFor] may still go out now. */
    private fun stillSameAccount(startedFor: String) =
        startedFor.isNotEmpty() && configStore.activeAccountHexPubkey.value == startedFor

    /** Whether this conversation already contains any NIP-04 (legacy) messages. */
    val hasNIP04Messages: StateFlow<Boolean> = messages
        .map { msgs -> msgs.any { it.isNIP04 } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /** Selected send protocol. false = NIP-17 (default, encrypted), true = NIP-04 (legacy). */
    private val _useNIP04 = MutableStateFlow(false)
    val useNIP04 = _useNIP04.asStateFlow()

    /** The message box. A send clears it and a failed one hands the text back. */
    val messageField = TextFieldState()

    private val _isSending = MutableStateFlow(false)
    val isSending = _isSending.asStateFlow()

    /** The photos and videos for the next message, up to 10 (DMMultiAttach). */
    private val tray = DMAttachmentTray<Uri>(DMPastedImage::discard)
    internal val attachments = tray.items

    /** "Sending 2 of 5…" while a run of photos goes out. */
    private val _sendStage = MutableStateFlow<String?>(null)
    val sendStage = _sendStage.asStateFlow()

    /** Why this account can't use DMs, or null when it can. See DMService.dmUnavailable. */
    val dmUnavailable: StateFlow<String?> = dmService.dmUnavailable

    /** Set when a send fails; the screen shows it in the "Failed to Send" alert. */
    private val _sendError = MutableStateFlow<String?>(null)
    val sendError = _sendError.asStateFlow()
    fun clearSendError() { _sendError.value = null }

    /** Paste Photo found no photo on the clipboard (iOS says the same). */
    fun noClipboardPhoto() { _sendError.value = "There's no photo on the clipboard." }

    /** Called while the thread is on screen, so its notifications stay quiet. */
    fun setVisible(visible: Boolean) {
        if (visible) {
            dmService.visibleConversation = counterpartyPubkey
        } else if (dmService.visibleConversation == counterpartyPubkey) {
            dmService.visibleConversation = null
        }
    }

    init {
        viewModelScope.launch { configStore.activeAccountHexPubkey.collect { onActiveAccount(it) } }
        viewModelScope.launch {
            nostrService.fetchMissingProfiles(com.nostrvault.data.model.DMRoom.members(counterpartyPubkey))
            dmService.markConversationRead(counterpartyPubkey)
        }
        // Drain any queued (Amber) decrypts while the thread is open so newly
        // arrived messages appear without leaving the conversation.
        viewModelScope.launch {
            dmService.decryptPending()
            dmService.pendingDecryptCount.collect { if (it > 0) dmService.decryptPending() }
        }
    }

    fun setMessageText(text: String) { messageField.setTextAndPlaceCursorAtEnd(text) }

    /** A member picked from the @ strip: their nprofile replaces the @query. Text only, never a p tag (NIP-17). */
    fun insertMention(active: com.nostrvault.ui.components.MessageMentionQuery.Active, pubkey: String) {
        val insertion = com.nostrvault.ui.components.MessageMentionQuery.insertion(pubkey) ?: return
        val (_, caret) = com.nostrvault.ui.components.MessageMentionQuery.apply(messageField.text.toString(), active, insertion)
        messageField.edit {
            replace(active.start, active.end.coerceAtMost(length), insertion)
            selection = androidx.compose.ui.text.TextRange(caret)
        }
    }

    /** Picked in order, up to 10; in NIP-04 one, replacing the one there. */
    fun attach(uris: List<Uri>) {
        if (uris.isEmpty() || _isSending.value) return
        val added = tray.add(uris, _useNIP04.value)
        if (added < uris.size) _sendError.value = "A message holds at most ${DMMultiAttach.MAX_ITEMS} photos or videos, so $added were added."
    }
    fun removeAttachment(id: Long) = tray.remove(id)
    fun pickRoom() = tray.room(_useNIP04.value)

    /** A photo pasted, dropped or sent from the keyboard: copied, then attached like a picked one. */
    fun attachPastedImage(uri: Uri) {
        if (_isSending.value) return
        viewModelScope.launch {
            val copy = DMPastedImage.copy(context, uri)
            if (copy == null) {
                _sendError.value = "Couldn't read that photo."
            } else {
                if (tray.add(listOf(copy), _useNIP04.value) == 0) {
                    _sendError.value = "A message holds at most ${DMMultiAttach.MAX_ITEMS} photos or videos."
                }
            }
        }
    }

    /** Set once the chat is gone, so a send still finishing knows no one is here to hand the words back to. */
    @Volatile private var left = false

    override fun onCleared() {
        left = true
        if (!_isSending.value) tray.discardAll()
    }

    fun toggleProtocol() { _useNIP04.value = !_useNIP04.value }

    /** "Not sent" bubbles (DMDelivery): Try again, and Remove. */
    fun canRetry(message: DMMessage) = dmService.canRetry(message)
    fun retrySend(id: String) = dmService.retrySend(counterpartyPubkey, id)
    fun removeUnsent(id: String) = dmService.removeUnsent(counterpartyPubkey, id)

    fun sendMessage() {
        val text = messageField.text.toString().trim()
        val items = tray.items.value
        if ((text.isBlank() && items.isEmpty()) || _isSending.value) return
        val account = openedFor
        if (!stillSameAccount(account)) return
        // Before the box is cleared: the text stays so the key can be taken out.
        if (com.nostrvault.util.SecretKeyLeak.containsSecretKey(text)) {
            _sendError.value = com.nostrvault.util.SecretKeyLeak.MESSAGE
            return
        }

        // Not this chat's scope: leaving while a photo or video prepares must not lose it (B5).
        dmService.launchDetached {
            _isSending.value = true
            messageField.clearText()
            tray.clearFailures()
            var wordsSent = false
            var failed = 0
            try {
                if (!_useNIP04.value) {
                    // NIP-17: words as a kind 14, then each photo or video locked as its own kind 15, in
                    // order (DMMultiSend); one that fails stays on the tray in red and the rest still go.
                    failed = DMMultiSend.run(
                        context, text, items, counterpartyPubkey, blossomService, dmService,
                        stillOk = { stillSameAccount(account) },
                        onWordsSent = { wordsSent = true },
                        onProgress = { _sendStage.value = it },
                        onSent = { tray.sent(it.id); DMPastedImage.discard(it.media) },
                        onFailed = { item, reason -> tray.markFailed(item.id, reason) },
                    )
                } else {
                    sendLegacy(text, items.firstOrNull(), account)
                }
                if (left && failed > 0) {
                    val name = chatName()
                    notificationManager.showError(DMSendFailure.leftChatMediaFailure(name, failed))
                    tray.discardAll()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (left) {
                    // The chat was left: nowhere to hand it back, so say it didn't go.
                    tray.discardAll()
                    val name = chatName()
                    notificationManager.showError(DMSendFailure.leftChatFailure(name, items.isNotEmpty(), e))
                    return@launchDetached
                }
                // Hand the message back unless something new was typed meanwhile (not words already sent).
                if (messageField.text.isEmpty() && !wordsSent) messageField.setTextAndPlaceCursorAtEnd(text)
                _sendError.value = DMSendFailure.message(e)
            } finally {
                _sendStage.value = null
                _isSending.value = false
            }
        }
    }

    /** NIP-04 has no file message: the one photo or video is uploaded and its link goes in the text. */
    private suspend fun sendLegacy(text: String, item: DMPickedItem<Uri>?, account: String) {
        // The photo goes up first: a message naming a URL no server holds would reach them as a dead link (as iOS).
        val imageUrl = item?.let { DMMultiSend.legacyLink(context, it.media, blossomService) ?: throw DMPhotoUploadException() }
        val content = buildString {
            append(text)
            if (imageUrl != null) {
                if (text.isNotEmpty()) append("\n")
                append(imageUrl)
            }
        }
        // An account switch during the upload: it was written as the old account.
        if (!stillSameAccount(account)) return
        if (content.isNotEmpty()) dmService.sendMessage(counterpartyPubkey, content, true)
        item?.let { tray.sent(it.id); DMPastedImage.discard(it.media) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DMThreadScreen(
    counterpartyPubkey: String,
    onProfileClick: (String) -> Unit,
    /** Null in the inbox's two-pane layout, where there is nothing to go back to. */
    onBack: (() -> Unit)?,
    /** Typed into the message box on open, for the owner to edit or send. */
    initialMessage: String? = null,
    viewModel: DMThreadViewModel = hiltViewModel(),
) {
    LaunchedEffect(initialMessage) {
        if (initialMessage != null && viewModel.messageField.text.isEmpty()) {
            viewModel.setMessageText(initialMessage)
        }
    }
    // Another account now: this chat was the old account's (Messages check A5).
    val closedBySwitch by viewModel.closedBySwitch.collectAsState()
    LaunchedEffect(closedBySwitch) { if (closedBySwitch) onBack?.invoke() }
    val messages by viewModel.messages.collectAsState()
    val counterpartyProfile by viewModel.counterpartyProfile.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val reactionChips by viewModel.reactionChips.collectAsState()
    val isRoom = viewModel.isRoom
    val roomTitle = if (isRoom) DMRoomNames.title(counterpartyPubkey, profiles) else null
    val isSending by viewModel.isSending.collectAsState()
    val useNIP04 by viewModel.useNIP04.collectAsState()
    val hasNIP04Messages by viewModel.hasNIP04Messages.collectAsState()
    val attachments by viewModel.attachments.collectAsState()
    val sendStage by viewModel.sendStage.collectAsState()
    val sendError by viewModel.sendError.collectAsState()
    val dmUnavailable by viewModel.dmUnavailable.collectAsState()
    val listState = rememberLazyListState()
    val colors = LocalNostrVaultColors.current

    // Up to 10 at once, in the order picked (DMMultiAttach); NIP-04 takes one.
    val imagesPicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(DMMultiAttach.MAX_ITEMS),
    ) { uris -> viewModel.attach(uris) }
    val imagePicker = rememberLauncherForActivityResult(
        ActivityResultContracts.PickVisualMedia(),
    ) { uri -> uri?.let { viewModel.attach(listOf(it)) } }

    sendError?.let { DMSendFailedDialog(it, onDismiss = viewModel::clearSendError) }

    DisposableEffect(viewModel) {
        viewModel.setVisible(true)
        onDispose {
            viewModel.setVisible(false)
            // The opened video (up to 100 MB in memory) goes with the thread.
            DMOpenedVideo.clear()
        }
    }

    // Opens at the newest message without animating down from the top. A new
    // message only scrolls the chat when you were already at the bottom or sent
    // it yourself; reading older messages, nothing pulls you away.
    // "At the bottom" is whether the previous newest message is still on
    // screen: true at the bottom, false once scrolled up, whatever the layout
    // has done with the new one meanwhile.
    // The keyboard opening keeps the newest message above the box (B8).
    KeepNewestAboveKeyboard(listState)
    var previousNewestId by remember { mutableStateOf<String?>(null) }
    val newest = messages.lastOrNull()
    LaunchedEffect(newest?.id) {
        if (newest == null) return@LaunchedEffect
        val before = previousNewestId
        previousNewestId = newest.id
        if (before == null) {
            listState.scrollToItem(messages.size - 1)
            return@LaunchedEffect
        }
        val beforeIndex = messages.indexOfLast { it.id == before }
        val visible = listState.layoutInfo.visibleItemsInfo.map { it.index }
        if (DMThreadFollow.followsNewest(beforeIndex in visible, newest.isFromMe)) {
            listState.animateScrollToItem(messages.size - 1)
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        // A room has no one profile to open.
                        modifier = if (isRoom) Modifier else Modifier.clickable { onProfileClick(counterpartyPubkey) },
                    ) {
                        // iOS: a 28pt avatar with the generated fallback, name in 15 semibold.
                        AvatarImage(
                            url = counterpartyProfile?.pictureURL,
                            pubkey = DMRoomNames.face(counterpartyPubkey),
                            size = 28.dp,
                            displayName = counterpartyProfile?.bestName,
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(
                            text = roomTitle ?: counterpartyProfile?.bestName
                                ?: counterpartyPubkey.take(8) + "\u2026",
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                navigationIcon = {
                    if (onBack != null) {
                        IconButton(onClick = onBack) {
                            Icon(NostrVaultIcons.Back, contentDescription = "Back")
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        bottomBar = {
            Column {
                // Watch-only: there is no key on this device to seal a message
                // with, so the box is replaced by the reason rather than
                // letting every send fail into an alert.
                val blocked = dmUnavailable
                if (blocked != null) {
                    DMUnavailableNotice(blocked)
                } else {
                    // NIP-04 has no rooms: a room is NIP-17 only.
                    if (!isRoom) ProtocolToggleRow(
                        useNIP04 = useNIP04,
                        onToggle = viewModel::toggleProtocol,
                    )
                    // @ names a member of this chat (MessageMentionQuery).
                    ChatMentionStrip(
                        text = viewModel.messageField.text.toString(),
                        caret = viewModel.messageField.selection.end,
                        members = remember(counterpartyPubkey) { com.nostrvault.data.model.DMRoom.members(counterpartyPubkey) },
                        profiles = profiles,
                        me = viewModel.myPubkey,
                        onPick = viewModel::insertMention,
                    )
                    MessageInputBar(
                        field = viewModel.messageField,
                        isSending = isSending,
                        attachments = attachments,
                        sendStage = sendStage,
                        canPick = viewModel.pickRoom() > 0,
                        onPasteImage = viewModel::attachPastedImage,
                        onNoClipboardPhoto = viewModel::noClipboardPhoto,
                        onSend = viewModel::sendMessage,
                        onPickImage = {
                            // Photos and videos from one button (Logen 2026-11-06).
                            val request = PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
                            if (useNIP04) imagePicker.launch(request) else imagesPicker.launch(request)
                        },
                        onRemove = viewModel::removeAttachment,
                    )
                }
            }
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            if (hasNIP04Messages) {
                NIP04WarningBanner()
            }

            if (messages.isEmpty()) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.fillMaxSize(),
                ) {
                    Text(
                        text = "Start a conversation",
                        color = SecondaryText,
                        fontSize = 15.sp,
                    )
                }
            } else {
                LazyColumn(
                    state = listState,
                    // iOS spacing: 10 between bubbles, 12 at the sides.
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.fillMaxSize(),
                ) {
                    items(
                        items = messages,
                        key = { it.id },
                    ) { message ->
                        MessageBubble(
                            message = message,
                            isFromMe = message.senderPubkey == viewModel.myPubkey,
                            profiles = profiles,
                            showSender = isRoom,
                            onRetry = if (viewModel.canRetry(message)) {
                                { viewModel.retrySend(message.id) }
                            } else null,
                            onRemove = { viewModel.removeUnsent(message.id) },
                            onProfileClick = onProfileClick,
                            chips = message.rumorId?.let { reactionChips[it] }.orEmpty(),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun NIP04WarningBanner() {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        modifier = Modifier
            .fillMaxWidth()
            .background(ZapOrange.copy(alpha = 0.08f))
            .padding(horizontal = 14.dp, vertical = 8.dp),
    ) {
        Icon(
            imageVector = NostrVaultIcons.Alert,
            contentDescription = null,
            tint = ZapOrange.copy(alpha = 0.9f),
            modifier = Modifier.size(13.dp),
        )
        Text(
            text = "Some messages use NIP-04 (legacy encryption). New messages default to NIP-17.",
            color = ZapOrange.copy(alpha = 0.9f),
            fontSize = 11.sp,
            fontWeight = FontWeight.Medium,
        )
    }
}

@Composable
private fun MessageBubble(
    message: DMMessage,
    isFromMe: Boolean,
    profiles: Map<String, FeedProfile> = emptyMap(),
    /** In a room, each message from someone else carries their name above it. */
    showSender: Boolean = false,
    onRetry: (() -> Unit)? = null,
    onRemove: () -> Unit = {},
    onProfileClick: (String) -> Unit = {},
    chips: List<com.nostrvault.data.model.ReactionChip> = emptyList(),
) {
    val colors = LocalNostrVaultColors.current
    val oled = LocalOledMode.current

    // iOS DMThreadView bubbles: own = solid primary→primaryDark gradient with
    // white text, others = dark gray; 75% max width, radius 18 with a 6dp tail.
    val bubbleShape = RoundedCornerShape(
        topStart = 18.dp,
        topEnd = 18.dp,
        bottomStart = if (isFromMe) 18.dp else 6.dp,
        bottomEnd = if (isFromMe) 6.dp else 18.dp,
    )
    val otherBubbleColor = lightOr(Surface1, if (oled) Color(0xFF14141A) else Color(0xFF292933))

    // A photo sent as its Blossom link shows as the photo; tap opens the viewer (iOS #288).
    val parts = remember(message.content) { DMAttachment.split(message.content, withVideos = true) }
    val zoomOrigin = remember { MediaZoomSources.newOrigin() }
    val showText = parts.text.isNotEmpty() || (parts.images.isEmpty() && parts.videos.isEmpty())
    val media = remember(parts) { parts.images + parts.videos }

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val maxBubbleWidth = maxWidth * 0.75f
        val photoSize = minOf(240.dp, maxWidth * 0.6f)
        // iOS: who sent it, a 28pt avatar beside their bubbles, level with the time.
        Row(verticalAlignment = Alignment.Bottom, modifier = Modifier.fillMaxWidth()) {
            if (!isFromMe) {
                val sender = profiles[message.senderPubkey]
                if (sender != null) {
                    AvatarImage(
                        url = sender.pictureURL,
                        pubkey = message.senderPubkey,
                        size = 28.dp,
                        displayName = sender.bestName,
                    )
                } else {
                    Box(Modifier.size(28.dp).background(SecondaryText.copy(alpha = 0.2f), CircleShape))
                }
                Spacer(Modifier.width(8.dp))
            }
            Column(
                horizontalAlignment = if (isFromMe) Alignment.End else Alignment.Start,
                modifier = Modifier.weight(1f),
            ) {
                if (showSender && !isFromMe) {
                    Text(
                        text = DMRoomNames.name(message.senderPubkey, profiles),
                        color = SecondaryText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(start = 6.dp, bottom = 2.dp),
                    )
                }
                Column(
                    modifier = Modifier
                        .widthIn(max = maxBubbleWidth)
                        .clip(bubbleShape)
                        .background(
                            brush = if (isFromMe) {
                                Brush.linearGradient(listOf(colors.primary, colors.primaryDark))
                            } else {
                                Brush.linearGradient(listOf(otherBubbleColor, otherBubbleColor))
                            },
                        ),
                ) {
                    parts.images.forEachIndexed { index, url ->
                        RetryableAsyncImage(
                            model = url,
                            contentDescription = "Photo",
                            contentScale = ContentScale.Crop,
                            modifier = Modifier
                                .size(photoSize)
                                .mediaZoomSource(MediaSourceKey(zoomOrigin, index), crop = true)
                                .clickable { FullScreenMediaRouter.open(media, index, zoomOrigin, minimize = false) },
                        )
                    }
                    parts.videos.forEachIndexed { index, url ->
                        val open = { FullScreenMediaRouter.open(media, parts.images.size + index, zoomOrigin, minimize = false) }
                        // A locked video (kind 15) opens here, with its size and progress; a plain link plays in the viewer.
                        if (com.nostrvault.service.DMFile.isFileLink(url)) {
                            DMLockedVideoTile(link = url, size = photoSize, onOpen = open)
                        } else {
                            DMVideoTile(size = photoSize, onClick = open)
                        }
                    }
                    if (showText) {
                        // Long-press selects, as iOS .textSelection(.enabled). The
                        // accent-colored selection would vanish on our own accent
                        // bubble, so it is white there.
                        val selectionColors = if (isFromMe) {
                            TextSelectionColors(handleColor = OnAccent, backgroundColor = OnAccent.copy(alpha = 0.35f))
                        } else {
                            TextSelectionColors(handleColor = colors.primary, backgroundColor = colors.primary.copy(alpha = 0.4f))
                        }
                        CompositionLocalProvider(LocalTextSelectionColors provides selectionColors) {
                            SelectionContainer {
                                // Known people's mentions are tappable names (MessageMentions).
                                MessageMentionText(
                                    text = parts.text,
                                    profiles = profiles,
                                    onProfileClick = onProfileClick,
                                    // Readable on both bubbles in light and dark: their
                                    // bubble is white in light mode.
                                    color = if (isFromMe) OnAccent else PrimaryText,
                                    fontSize = 15.sp,
                                    lineHeight = 20.sp,
                                    modifier = Modifier.padding(
                                        start = 14.dp,
                                        end = 14.dp,
                                        top = 10.dp,
                                        bottom = if (message.isNIP04) 4.dp else 10.dp,
                                    ),
                                )
                            }
                        }
                    }
                    if (message.isNIP04) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                            modifier = Modifier.padding(
                                start = 14.dp,
                                end = 14.dp,
                                top = if (showText) 0.dp else 8.dp,
                                bottom = 10.dp,
                            ),
                        ) {
                            Icon(
                                imageVector = NostrVaultIcons.LockOpen,
                                contentDescription = null,
                                tint = ZapOrange.copy(alpha = 0.8f),
                                modifier = Modifier.size(10.dp),
                            )
                            Text(
                                text = "NIP-04",
                                color = ZapOrange.copy(alpha = 0.8f),
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Medium,
                            )
                        }
                    }
                }
                // Reactions sit over the bubble's lower corner, iMessage style.
                MessageReactionChips(chips, Modifier.offset(y = (-6).dp).padding(horizontal = 8.dp))
                Spacer(Modifier.height(3.dp))
                val sendState = message.sendState
                if (isFromMe && sendState != null) {
                    DMSendFooter(sendState, message.failure, onRetry, onRemove)
                } else {
                    Text(
                        // iOS: relative, "5 minutes ago".
                        text = RelativeTime.numeric(message.timestamp, System.currentTimeMillis() / 1000),
                        color = SecondaryText.copy(alpha = 0.7f),
                        fontSize = 11.sp,
                    )
                }
            }
        }
    }
}

@Composable
private fun MessageInputBar(
    field: TextFieldState,
    isSending: Boolean,
    attachments: List<DMPickedItem<Uri>>,
    sendStage: String?,
    canPick: Boolean,
    onPasteImage: (Uri) -> Unit,
    onNoClipboardPhoto: () -> Unit,
    onSend: () -> Unit,
    onPickImage: () -> Unit,
    onRemove: (Long) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    val canSend = (field.text.isNotBlank() || attachments.isNotEmpty()) && !isSending

    Surface(
        color = SecondaryGroupedBg,
        tonalElevation = 2.dp,
    ) {
        Column(modifier = Modifier.navigationBarsPadding()) {
            sendStage?.let {
                Text(it, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(start = 16.dp, top = 8.dp))
            }
            if (attachments.isNotEmpty()) {
                DMAttachmentRow(attachments, isSending, onRemove)
            }

            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 12.dp, vertical = 8.dp),
            ) {
                DMPhotoButton(
                    enabled = !isSending && canPick,
                    onPick = onPickImage,
                    onPaste = onPasteImage,
                    onNoPhoto = onNoClipboardPhoto,
                )

                DMMessageField(
                    state = field,
                    onPasteImage = { if (!isSending) onPasteImage(it) },
                    modifier = Modifier.weight(1f),
                )

                Spacer(Modifier.width(8.dp))

                // iOS: a white arrow in a filled circle, purple when it can send; "Send 5" / "Retry 2" for several.
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .widthIn(min = 48.dp)
                        .clip(CircleShape)
                        .clickable(enabled = canSend, role = androidx.compose.ui.semantics.Role.Button, onClick = onSend),
                ) {
                    if (isSending) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(20.dp),
                            strokeWidth = 2.dp,
                            color = colors.primary,
                        )
                    } else {
                        DMSendButtonFace(
                            DMMultiAttach.label(attachments.size, attachments.count { it.failure != null }),
                            enabled = canSend,
                            accent = colors.primary,
                        )
                    }
                }
            }
        }
    }
}

/** When a new newest message makes the open chat scroll to it. */
internal object DMThreadFollow {
    /** Only if you were at the bottom already, or you sent it. */
    fun followsNewest(wasAtBottom: Boolean, newestIsMine: Boolean): Boolean = wasAtBottom || newestIsMine
}
