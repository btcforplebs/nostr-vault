package com.nostrvault.ui.screens.dm

import com.nostrvault.ui.components.ChatAttachMenu
import com.nostrvault.ui.screens.groups.GroupComposerTray
import com.nostrvault.ui.screens.groups.GroupMediaSender
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import com.nostrvault.ui.components.AvatarImage
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import coil.compose.AsyncImage
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DMService
import com.nostrvault.service.MediaPrivacy
import com.nostrvault.service.NostrService
import com.nostrvault.service.launchDetached
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import com.nostrvault.service.blockedPubkeys
import com.nostrvault.service.isBlocked
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import javax.inject.Inject
import com.nostrvault.ui.components.ProseKeyboardOptions
import com.nostrvault.ui.components.WrittenAs

/**
 * Compose a brand-new DM, picking a recipient by profile search or npub.
 * Port of MessageComposerView.swift (iOS new-message composer).
 */

@HiltViewModel
class NewMessageViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    @ApplicationContext private val context: Context,
    private val dmService: DMService,
    private val nostrService: NostrService,
    private val blossomService: BlossomService,
    private val feedService: com.nostrvault.service.FeedService,
    private val vaultMedia: com.nostrvault.ui.screens.BlossomPickerMedia,
    private val notificationManager: com.nostrvault.ui.notification.NotificationManager,
) : ViewModel() {

    /** Optional pre-locked recipient (e.g. opened from a profile). null = free picker. */
    private val lockedRecipient: String? = savedStateHandle["pubkey"]

    /** Opened from a profile: the recipient is fixed, so the chip shows no X. */
    val recipientLocked: Boolean get() = lockedRecipient != null

    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    private val _selectedRecipient = MutableStateFlow(lockedRecipient)
    val selectedRecipient: StateFlow<String?> = _selectedRecipient.asStateFlow()

    private val _searchText = MutableStateFlow("")
    val searchText: StateFlow<String> = _searchText.asStateFlow()

    private val _messageText = MutableStateFlow("")
    val messageText: StateFlow<String> = _messageText.asStateFlow()

    private val _isSending = MutableStateFlow(false)
    val isSending: StateFlow<Boolean> = _isSending.asStateFlow()

    /** The photos and videos for the message, up to 10, sent in order (DMMultiAttach, as in a chat). */
    private val tray = DMAttachmentTray<GroupMediaSender.Item>(GroupMediaSender::discard)
    internal val attachments: StateFlow<List<DMPickedItem<GroupMediaSender.Item>>> = tray.items

    /** "Sending 2 of 5…" while a run of photos goes out. */
    private val _sendStage = MutableStateFlow<String?>(null)
    val sendStage: StateFlow<String?> = _sendStage.asStateFlow()

    /** Set when a send fails; the screen shows it in the "Failed to Send" alert. */
    private val _sendError = MutableStateFlow<String?>(null)
    val sendError: StateFlow<String?> = _sendError.asStateFlow()
    fun clearSendError() { _sendError.value = null }

    /** Who is how close, for ranking the "To:" names; read once, the picker is short-lived. */
    private val recipientCircle by lazy {
        com.nostrvault.data.model.PeopleSearchRank.Circle(
            own = setOf(nostrService.activeHexPubkey),
            follows = feedService.followedPubkeys.value.toHashSet(),
            web = feedService.webOfTrustForRanking(),
            copy = feedService.discoveryReach.copy.value,
        )
    }

    /** Search results: an npub, nprofile or hex key (one hit), or a name search; never someone blocked (DMRecipientInput). */
    val searchResults: StateFlow<List<String>> =
        combine(_searchText, nostrService.profiles) { query, profs ->
            DMRecipientInput.results(query, profs, dmService.blockedPubkeys(), recipientCircle)
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    /** Why this account can't send DMs (watch-only), or null when it can (B12). */
    val dmUnavailable: StateFlow<String?> = dmService.dmUnavailable

    /** The recipient is someone you blocked (opened from their profile): sending is off (B3). */
    val recipientBlocked: StateFlow<Boolean> =
        _selectedRecipient.map { it != null && dmService.isBlocked(it) }
            .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val canSend: StateFlow<Boolean> =
        combine(_messageText, _selectedRecipient, tray.items, recipientBlocked) { msg, recipient, items, blocked ->
            recipient != null && !blocked && (msg.trim().isNotEmpty() || items.isNotEmpty())
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    init {
        viewModelScope.launch {
            lockedRecipient?.let { nostrService.fetchMissingProfiles(listOf(it)) }
        }
    }

    fun profileFor(pubkey: String): FeedProfile? = profiles.value[pubkey]

    fun setSearchText(text: String) { _searchText.value = text }

    fun selectRecipient(pubkey: String) {
        _selectedRecipient.value = pubkey
        _searchText.value = ""
        viewModelScope.launch { nostrService.fetchMissingProfiles(listOf(pubkey)) }
    }

    /** Recipient can only be cleared when it wasn't pre-locked. */
    fun clearRecipient() {
        if (lockedRecipient == null) _selectedRecipient.value = null
    }

    /** The account the words and photos in the box were written on (WrittenAs); "" while it is empty. */
    private var writtenAs = ""

    private fun boxChanged() {
        writtenAs = WrittenAs.next(
            writtenAs, nostrService.activeHexPubkey, _messageText.value.isNotBlank() || tray.items.value.isNotEmpty(),
        )
    }

    fun setMessageText(text: String) { _messageText.value = text; boxChanged() }

    fun attach(uris: List<Uri>) = attachItems(uris.map { GroupMediaSender.Item.Picked(it) })

    /** From your Vault (the + menu), as in a chat (DMVaultSend). */
    fun attachVault(items: List<com.nostrvault.ui.screens.BlossomMediaItem>) = attachItems(items.map { GroupMediaSender.Item.Hosted(it) })

    suspend fun loadVaultMedia(): List<com.nostrvault.ui.screens.BlossomMediaItem> = vaultMedia.load()

    /** A photo copied in another app (the + menu's Paste Photo). */
    fun attachPastedImage(uri: Uri) {
        if (_isSending.value) return
        viewModelScope.launch {
            DMPastedImage.copy(context, uri)?.let { attachItems(listOf(GroupMediaSender.Item.Picked(it))) }
                ?: run { _sendError.value = "Couldn't read that photo." }
        }
    }

    fun noClipboardPhoto() { _sendError.value = "There's no photo on the clipboard." }

    private fun attachItems(items: List<GroupMediaSender.Item>) {
        if (items.isEmpty() || _isSending.value) return
        val added = tray.add(items, nip04 = false)
        boxChanged()
        if (added < items.size) _sendError.value = "A message holds at most ${DMMultiAttach.MAX_ITEMS} photos or videos, so $added were added."
    }
    fun removeAttachment(id: Long) { tray.remove(id); boxChanged() }
    fun pickRoom() = tray.room(nip04 = false)

    /** The page was closed: a send still finishing has no box to hand anything back to. */
    private var left = false

    override fun onCleared() {
        left = true
        if (!_isSending.value) tray.discardAll()
    }

    private fun tellLeft(recipient: String, message: (String) -> String) =
        notificationManager.showError(message(DMRoomNames.name(recipient, nostrService.profiles.value)))

    fun send(onSent: (String) -> Unit) {
        val recipient = _selectedRecipient.value ?: return
        val text = _messageText.value.trim()
        val items = tray.items.value
        if ((text.isEmpty() && items.isEmpty()) || _isSending.value) return
        val account = writtenAs.ifEmpty { nostrService.activeHexPubkey }
        // Written on another account: nothing goes out, and the box keeps it.
        if (!WrittenAs.mayGo(account, nostrService.activeHexPubkey)) {
            _sendError.value = WrittenAs.NOT_SENT
            return
        }

        // Not this page's scope: Back while it goes out must not cancel it (B5, as in a chat).
        dmService.launchDetached {
            _isSending.value = true
            tray.clearFailures()
            var wordsLeft = text.isNotEmpty()
            val failed = try {
                // Words as a kind 14, then each photo or video locked as its own kind 15, in order
                // (DMMultiSend, as in a chat); one that fails stays on the tray in red, with Retry.
                DMMultiSend.run(
                    context, text, items, recipient, blossomService, dmService,
                    stillOk = { nostrService.activeHexPubkey == account },
                    writtenAs = account,
                    onWordsSent = { _messageText.value = ""; wordsLeft = false }, // the words went: a retry must not send them twice
                    onProgress = { _sendStage.value = it },
                    onSent = { tray.sent(it.id); GroupMediaSender.discard(it.media) },
                    onFailed = { item, reason -> tray.markFailed(item.id, reason) },
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (left) tellLeft(recipient) { DMSendFailure.leftChatFailure(it, items.isNotEmpty(), e) }
                // The words didn't go: they and the photos stay in the box.
                _sendError.value = DMSendFailure.message(e)
                return@launchDetached
            } finally {
                _sendStage.value = null
                _isSending.value = false
                if (left) {
                    // The words wait in that chat, for the account that wrote them.
                    if (wordsLeft) DMHeldDrafts.keep(account, recipient, DMHeldDrafts.Held(text))
                    tray.discardAll()
                }
            }
            if (left) {
                if (wordsLeft) tellLeft(recipient) { WrittenAs.NOT_SENT }
                else if (failed > 0) tellLeft(recipient) { DMSendFailure.leftChatMediaFailure(it, failed) }
                return@launchDetached
            }
            // Switched midway: what hadn't gone yet stays in the box.
            if ((wordsLeft || failed > 0) && nostrService.activeHexPubkey != account) _sendError.value = WrittenAs.NOT_SENT
            else if (failed == 0) onSent(recipient)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NewMessageScreen(
    onMessageSent: (String) -> Unit,
    onBack: () -> Unit,
    viewModel: NewMessageViewModel = hiltViewModel(),
) {
    val selectedRecipient by viewModel.selectedRecipient.collectAsState()
    val searchText by viewModel.searchText.collectAsState()
    val searchResults by viewModel.searchResults.collectAsState()
    val messageText by viewModel.messageText.collectAsState()
    val isSending by viewModel.isSending.collectAsState()
    val canSend by viewModel.canSend.collectAsState()
    val attachments by viewModel.attachments.collectAsState()
    val sendStage by viewModel.sendStage.collectAsState()
    val sendError by viewModel.sendError.collectAsState()
    val recipientBlocked by viewModel.recipientBlocked.collectAsState()
    val dmUnavailable by viewModel.dmUnavailable.collectAsState()
    val colors = LocalNostrVaultColors.current

    sendError?.let { DMSendFailedDialog(it, onDismiss = viewModel::clearSendError) }

    // iOS MessageComposerView: Cancel and the title on top, the recipient
    // card, the message, then a Send capsule at the bottom right. The photo
    // button is Android's (iOS has none yet) and sits opposite Send.
    Scaffold(
        topBar = {
            TopAppBar(
                // Read out, not drawn, as in Messages (Logen c2bba1de).
                title = { com.nostrvault.ui.components.HiddenTitle("New Message") },
                navigationIcon = {
                    TextButton(onClick = onBack) {
                        Text("Cancel", color = colors.primaryText)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .imePadding(),
        ) {
            val recipient = selectedRecipient
            if (recipient != null) {
                RecipientChip(
                    pubkey = recipient,
                    profile = viewModel.profileFor(recipient),
                    // Null hides the X: a recipient locked from a profile can't be cleared.
                    onClear = if (viewModel.recipientLocked) null else viewModel::clearRecipient,
                )
                if (recipientBlocked) {
                    Text(
                        com.nostrvault.service.DMBlockedRecipientException.MESSAGE,
                        color = SecondaryText,
                        fontSize = 13.sp,
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                    )
                }
            } else {
                RecipientSearch(
                    searchText = searchText,
                    onSearchChange = viewModel::setSearchText,
                    results = searchResults,
                    profileFor = viewModel::profileFor,
                    onPick = viewModel::selectRecipient,
                )
            }

            HorizontalDivider(color = SeparatorColor, thickness = 0.5.dp)

            Column(
                modifier = Modifier
                    .weight(1f)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 4.dp),
            ) {
                Box(Modifier.padding(12.dp)) {
                    BasicTextField(
                        value = messageText,
                        onValueChange = viewModel::setMessageText,
                        keyboardOptions = ProseKeyboardOptions,
                        textStyle = TextStyle(color = PrimaryText, fontSize = 15.sp),
                        cursorBrush = SolidColor(colors.primary),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 120.dp)
                            .padding(horizontal = 5.dp, vertical = 8.dp),
                    )
                    if (messageText.isEmpty()) {
                        Text(
                            "Write a message...",
                            color = SecondaryText.copy(alpha = 0.5f),
                            fontSize = 15.sp,
                            modifier = Modifier.padding(horizontal = 5.dp, vertical = 8.dp),
                        )
                    }
                }

                sendStage?.let {
                    Text(it, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 16.dp))
                }
                if (attachments.isNotEmpty()) {
                    GroupComposerTray(attachments, isSending, viewModel::removeAttachment)
                }
            }

            HorizontalDivider(color = SeparatorColor.copy(alpha = 0.5f), thickness = 0.5.dp)

            // Watch-only: no key here to seal a message with, so say so instead
            // of a Send that can only fail (B12, as the chat already does).
            dmUnavailable?.let { DMUnavailableNotice(it) } ?: Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            ) {
                // Photos and videos, Vault items and Paste Photo, as in a chat (ChatAttachMenu, #3338).
                ChatAttachMenu(
                    room = viewModel.pickRoom(),
                    enabled = !isSending,
                    onPicked = viewModel::attach,
                    onVault = viewModel::attachVault,
                    loadVaultItems = viewModel::loadVaultMedia,
                    onPaste = viewModel::attachPastedImage,
                    onNoClipboardPhoto = viewModel::noClipboardPhoto,
                )
                Spacer(Modifier.weight(1f))
                if (isSending) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(20.dp),
                        strokeWidth = 2.dp,
                        color = colors.primary,
                    )
                } else {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .clip(CircleShape)
                            .background(if (canSend) colors.primary else colors.primary.copy(alpha = 0.3f))
                            .clickable(enabled = canSend, role = Role.Button) { viewModel.send(onMessageSent) }
                            .padding(horizontal = 18.dp, vertical = 10.dp),
                    ) {
                        val label = when (val l = DMMultiAttach.label(attachments.size, attachments.count { it.failure != null })) {
                            DMMultiAttach.SendLabel.Arrow -> "Send"
                            is DMMultiAttach.SendLabel.Send -> "Send ${l.count}"
                            is DMMultiAttach.SendLabel.Retry -> "Retry ${l.count}"
                        }
                        Text(label, color = OnAccent, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.width(6.dp))
                        Icon(
                            imageVector = NostrVaultIcons.Send,
                            contentDescription = null,
                            tint = OnAccent,
                            modifier = Modifier.size(13.dp),
                        )
                    }
                }
            }
        }
    }
}

/** "To:" over a card holding the search field and, while typing, up to 200dp of matches. */
@Composable
private fun RecipientSearch(
    searchText: String,
    onSearchChange: (String) -> Unit,
    results: List<String>,
    profileFor: (String) -> FeedProfile?,
    onPick: (String) -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    Column(modifier = Modifier.padding(vertical = 16.dp)) {
        Text(
            "To:",
            color = SecondaryText,
            fontSize = 12.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 16.dp),
        )
        Spacer(Modifier.height(8.dp))
        Column(
            modifier = Modifier
                .padding(horizontal = 16.dp)
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .background(TertiaryGroupedBg),
        ) {
            Box(Modifier.padding(12.dp)) {
                BasicTextField(
                    value = searchText,
                    onValueChange = onSearchChange,
                    singleLine = true,
                    textStyle = TextStyle(color = PrimaryText, fontSize = 15.sp),
                    cursorBrush = SolidColor(colors.primary),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    modifier = Modifier.fillMaxWidth(),
                )
                if (searchText.isEmpty()) Text("Search users...", color = PlaceholderText, fontSize = 15.sp)
            }
            if (searchText.isNotEmpty() && results.isNotEmpty()) {
                HorizontalDivider(color = SeparatorColor, thickness = 0.5.dp)
                LazyColumn(modifier = Modifier.heightIn(max = 200.dp)) {
                    itemsIndexed(items = results, key = { _, it -> it }) { index, pubkey ->
                        SearchResultRow(pubkey = pubkey, profile = profileFor(pubkey), onClick = { onPick(pubkey) })
                        if (index < results.lastIndex) {
                            HorizontalDivider(
                                color = SeparatorColor,
                                thickness = 0.5.dp,
                                modifier = Modifier.padding(start = 44.dp),
                            )
                        }
                    }
                }
            }
            // Nothing matched: say how to reach someone not loaded here (B2), instead of a blank card.
            if (DMRecipientInput.showsNoMatch(searchText, results)) {
                HorizontalDivider(color = SeparatorColor, thickness = 0.5.dp)
                Text(
                    DMRecipientInput.NO_MATCH,
                    color = SecondaryText,
                    fontSize = 13.sp,
                    modifier = Modifier.padding(12.dp),
                )
            }
        }
    }
}

@Composable
private fun SearchResultRow(
    pubkey: String,
    profile: FeedProfile?,
    onClick: () -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        AvatarImage(url = profile?.pictureURL, pubkey = pubkey, size = 32.dp, displayName = profile?.bestName)
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = profile?.bestName ?: pubkey.take(8),
                color = PrimaryText,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = pubkey.take(12) + "…",
                color = SecondaryText,
                fontSize = 11.sp,
                fontFamily = FontFamily.Monospace,
            )
        }
    }
}

/** The picked recipient on a card, with an X to clear it unless it came locked from a profile. */
@Composable
private fun RecipientChip(
    pubkey: String,
    profile: FeedProfile?,
    onClear: (() -> Unit)?,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(TertiaryGroupedBg)
            .padding(12.dp),
    ) {
        AvatarImage(url = profile?.pictureURL, pubkey = pubkey, size = 32.dp, displayName = profile?.bestName)
        Spacer(Modifier.width(12.dp))
        Text(
            text = profile?.bestName ?: pubkey.take(8),
            color = PrimaryText,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (onClear != null) {
            IconButton(onClick = onClear, modifier = Modifier.size(28.dp)) {
                Icon(
                    imageVector = NostrVaultIcons.Dismiss,
                    contentDescription = "Clear recipient",
                    tint = SecondaryText.copy(alpha = 0.6f),
                    modifier = Modifier.size(18.dp),
                )
            }
        }
    }
}
