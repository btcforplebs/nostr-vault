package com.nostrvault.ui.screens

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.vectorResource
import com.nostrvault.R
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LifecycleEventEffect
import com.nostrvault.data.model.Draft
import com.nostrvault.ui.components.PlainRefBar
import com.nostrvault.ui.components.showingPost
import com.nostrvault.ui.components.AccountSwitcherSheet
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.components.QuotedNoteCard
import com.nostrvault.ui.theme.*
import kotlinx.coroutines.launch
import com.nostrvault.ui.components.ProseKeyboardOptions

/**
 * Compose new note screen with text input and publish action.
 * Supports replying to notes via NIP-10 e/p tags.
 */

/**
 * Whether closing the composer with [content] asks to keep it as a draft: more
 * than a stray word, the same bar iOS ComposeView.handleCancelTapped uses, or
 * any photo or video attached.
 */
internal fun composeNeedsDraftPrompt(content: String, attachments: Int = 0): Boolean {
    val trimmed = content.trim()
    return attachments > 0 || trimmed.isNotEmpty() && (trimmed.contains(' ') || trimmed.length > 10)
}

/** The draft question's second line when [without] photos or videos have no link yet; null for none. */
internal fun composeLeftOutOfDraft(without: Int, savesAnything: Boolean = true): String? = when {
    without == 0 -> null
    !savesAnything -> "Nothing has finished uploading, so there's nothing to save in a draft yet. Keep editing to wait for it."
    without == 1 -> "One photo or video hasn't finished uploading, so the draft won't have it. Keep editing to wait for it."
    else -> "$without photos or videos haven't finished uploading, so the draft won't have them. Keep editing to wait for them."
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun ComposeNoteScreen(
    replyToNoteId: String? = null,
    onPublished: () -> Unit,
    onBack: () -> Unit,
    onOpenDrafts: () -> Unit = {},
    onOpenMediaServers: () -> Unit = {},
    viewModel: ComposeNoteViewModel = hiltViewModel(),
) {
    val content by viewModel.content.collectAsState()
    val drafts by viewModel.drafts.collectAsState()
    val targetRelays by viewModel.targetRelays.collectAsState()
    val fetchingGif by viewModel.isFetchingGif.collectAsState()
    val isPublishing by viewModel.isPublishing.collectAsState()
    val isUploading by viewModel.isUploading.collectAsState()
    val uploadMessage by viewModel.uploadMessage.collectAsState()
    val error by viewModel.error.collectAsState()
    val replyingToName by viewModel.replyingToName.collectAsState()
    val quotedNote by viewModel.quotedNote.collectAsState()
    val replyParent by viewModel.replyParent.collectAsState()
    val replyParentPicture by viewModel.replyParentPicture.collectAsState()
    val replyParentPreview by viewModel.replyParentPreview.collectAsState()
    // iOS focuses the editor 0.3s after the composer opens.
    val editorFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        kotlinx.coroutines.delay(300)
        runCatching { editorFocus.requestFocus() }
    }
    val quotedProfile by viewModel.quotedProfile.collectAsState()
    val attachments by viewModel.attachments.collectAsState()
    val uploadServers by viewModel.uploadServers.collectAsState()
    val showBlossomPicker by viewModel.showBlossomPicker.collectAsState()
    val mentionResults by viewModel.mentionResults.collectAsState()
    val emojiSuggestions by viewModel.emojiSuggestions.collectAsState()
    val accounts by viewModel.accounts.collectAsState()
    val activeAccount by viewModel.activeAccount.collectAsState()
    var showAccountSwitcher by remember { mutableStateOf(false) }
    // "Save this note as a draft?" — the X and the back gesture both ask once
    // there is something worth keeping (iOS ComposeView).
    var showDraftPrompt by remember { mutableStateOf(false) }
    // Backgrounded: the draft goes to the relay now, signed once (typing only saves it here).
    // A photo or video picker stops this screen too; that isn't leaving.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { viewModel.onComposerStopped() }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { viewModel.onComposerStarted() }
    val requestClose: () -> Unit = {
        if (viewModel.shouldAskToSaveDraft()) showDraftPrompt = true else onBack()
    }
    // Mid-send there is nothing to ask: the post keeps going after the
    // composer closes (ComposeNoteViewModel.publish), as on iPhone.
    BackHandler(onBack = if (isPublishing) onBack else requestClose)
    val colors = LocalNostrVaultColors.current
    val context = LocalContext.current

    // Local editing state with cursor tracking (drives @mention detection). Kept in
    // sync when the ViewModel changes `content` externally (draft restore, media insert).
    // Cursor at the end to start, so a photo picked before touching the text is not placed (it goes at the end).
    var textFieldValue by remember { mutableStateOf(TextFieldValue(content, TextRange(content.length))) }
    LaunchedEffect(content) {
        if (content != textFieldValue.text) {
            // A photo's link landing mid-text keeps the cursor where it was
            // (moved along if the link went in before it); a restored draft
            // puts it at the end.
            val old = textFieldValue
            val caret = if (old.text.isEmpty()) content.length
                else ComposeNoteDraft.shift(old.text, content, old.selection.start)
            textFieldValue = TextFieldValue(content, TextRange(caret))
        }
    }
    // Write / Preview. Preview swaps in for the editor, so the keyboard never squeezes either.
    var previewing by remember { mutableStateOf(false) }
    val draft by viewModel.draft.collectAsState()

    val pickerMaxItems = pickerMaxItems(attachments.size)
    val attachmentLimitReached = attachments.size >= MAX_ATTACHMENTS

    // Image picker launcher
    if (showDraftPrompt) {
        AlertDialog(
            onDismissRequest = { showDraftPrompt = false },
            title = { Text(if (viewModel.draftHasSomething()) "Save this note as a draft?" else "Leave without posting?") },
            text = viewModel.leftOutOfDraft()?.let { { Text(it) } },
            confirmButton = {
                if (viewModel.draftHasSomething()) TextButton(onClick = {
                    showDraftPrompt = false
                    viewModel.saveDraftNow()
                    onBack()
                }) { Text("Save Draft") }
            },
            dismissButton = {
                Row {
                    TextButton(onClick = {
                        showDraftPrompt = false
                        viewModel.discardDraft()
                        onBack()
                    }) { Text("Discard", color = ErrorRed) }
                    TextButton(onClick = { showDraftPrompt = false }) { Text("Keep Editing") }
                }
            },
        )
    }

    // Emoji button: the emoji panel docked under the toolbar, inserting at
    // the caret (ComposeEmojiPanel.kt). The keyboard coming back closes it.
    var showEmojiPanel by remember { mutableStateOf(false) }
    var emojiSearchFocused by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    val imeVisible = WindowInsets.isImeVisible
    LaunchedEffect(imeVisible, emojiSearchFocused) {
        if (imeVisible && !emojiSearchFocused) showEmojiPanel = false
    }
    BackHandler(enabled = showEmojiPanel) { showEmojiPanel = false }

    var showGifPicker by remember { mutableStateOf(false) }
    if (showGifPicker) {
        val saveGifs by viewModel.saveGifsToBlossom.collectAsState()
        com.nostrvault.ui.components.GifPickerSheet(
            onPick = { gif ->
                showGifPicker = false
                viewModel.pickGif(gif)
            },
            onDismiss = { showGifPicker = false },
            saveToBlossom = saveGifs,
            onSaveToBlossomChange = viewModel::setSaveGifsToBlossom,
        )
    }
    // Photo/Video: one picker for both (iOS photoVideoButton).
    val mediaPickerLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickMultipleVisualMedia(maxItems = pickerMaxItems)
    ) { uris ->
        if (uris.isNotEmpty()) {
            viewModel.addAttachments(uris, textFieldValue.selection.start)
        }
    }
    var showMemeSheet by remember { mutableStateOf(false) }
    if (showMemeSheet) {
        com.nostrvault.ui.screens.compose.meme.MemeSheet(
            onDismiss = { showMemeSheet = false },
            onAttach = { file, mime ->
                showMemeSheet = false
                viewModel.attachMeme(file, mime, textFieldValue.selection.start)
            },
        )
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    // Drafts, Preview and Post need the room (Logen c2bba1de): read out, not drawn.
                    com.nostrvault.ui.components.HiddenTitle(
                        when {
                            viewModel.isReply -> "Reply"
                            viewModel.isQuote -> "Quote"
                            else -> "New Note"
                        },
                    )
                },
                navigationIcon = {
                    IconButton(onClick = if (isPublishing) onBack else requestClose) {
                        Icon(NostrVaultIcons.Dismiss, contentDescription = "Cancel")
                    }
                },
                actions = {
                    // Draft picker badge (mirrors iOS ComposeView): shown only on a fresh
                    // compose when drafts exist, not while editing an existing draft.
                    if (drafts.isNotEmpty() && !viewModel.isEditingExistingDraft) {
                        Surface(
                            onClick = onOpenDrafts,
                            shape = CircleShape,
                            color = colors.primary.copy(alpha = 0.12f),
                            contentColor = colors.primary,
                            modifier = Modifier.padding(end = 4.dp),
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Description,
                                    contentDescription = "Drafts",
                                    modifier = Modifier.size(14.dp),
                                )
                                Spacer(Modifier.width(4.dp))
                                Text(
                                    text = "${drafts.size}",
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                        }
                    }
                    ComposeNotePreviewButton(previewing = previewing, onToggle = {
                        previewing = !previewing
                        if (previewing) {
                            keyboard?.hide()
                            showEmojiPanel = false
                        } else {
                            runCatching { editorFocus.requestFocus() }
                        }
                    })
                    Button(
                        onClick = { viewModel.publish(onPublished) },
                        // Uploads run while you type; Post waits only on the unfinished ones.
                        enabled = (content.isNotBlank() || attachments.isNotEmpty()) && !isPublishing && !fetchingGif,
                        colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
                        shape = RoundedCornerShape(20.dp),
                        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp),
                    ) {
                        if (isPublishing) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = PrimaryText,
                            )
                        } else {
                            Text(
                                text = "Post",
                                fontWeight = FontWeight.SemiBold,
                                color = PrimaryText,
                            )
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
        containerColor = WindowBackground,
    ) { padding ->
        // The editor fills what the keyboard leaves; the name chips, attached
        // media and toolbar dock on the keyboard edge so none of them hides
        // behind it or pushes the line being typed out of sight (iOS #532).
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .consumeWindowInsets(padding)
                .imePadding()
                .mediaDropTarget(enabled = !isPublishing && !attachmentLimitReached) { viewModel.addAttachments(it, textFieldValue.selection.start) },
        ) {
        Column(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 16.dp),
        ) {
            // Reply header (iOS ComposeView.replyHeader): the parent's avatar
            // on a thread line, "Replying to X...", then its text in 3 lines.
            replyParent?.let { parent ->
                ComposeReplyHeader(
                    parent = parent,
                    name = replyingToName ?: parent.pubkey.take(8),
                    pictureUrl = replyParentPicture,
                    preview = replyParentPreview,
                    modifier = Modifier.padding(bottom = 16.dp),
                )
            }
            targetRelays?.let { ComposeRelaysLine(it, Modifier.padding(bottom = 8.dp)) }

            if (previewing) {
                ComposeNotePreview(viewModel, Modifier.fillMaxWidth().weight(1f))
            } else
            // Posting-as avatar beside the editor (iOS: 36pt, long-press
            // switches the posting account).
            Row(
                verticalAlignment = Alignment.Top,
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
            ) {
                AvatarImage(
                    url = activeAccount?.avatarUrl,
                    pubkey = activeAccount?.hexPubkey ?: "",
                    size = 36.dp,
                    displayName = activeAccount?.displayName,
                    modifier = Modifier
                        .padding(top = 8.dp)
                        .combinedClickable(
                            onClickLabel = null,
                            onLongClickLabel = "Switch account",
                            onClick = {},
                            onLongClick = { showAccountSwitcher = true },
                        )
                        .semantics {
                            contentDescription = "Posting as ${activeAccount?.displayName ?: "Owner"}"
                        },
                )
                Spacer(Modifier.width(12.dp))

                Column(modifier = Modifier.weight(1f)) {
                    // Text input
                    OutlinedTextField(
                        value = textFieldValue,
                        onValueChange = { newValue ->
                            textFieldValue = newValue
                            viewModel.onContentChanged(newValue.text, newValue.selection.start)
                        },
                        // iOS shows the same prompt for a note, reply or quote.
                        placeholder = { Text("What's happening?", color = PlaceholderText) },
                        keyboardOptions = ProseKeyboardOptions,
                        // Post was tapped and waits on uploads: the text is what posts.
                        readOnly = isPublishing,
                        // Fills the space left and scrolls itself, which keeps the
                        // caret in view while typing.
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = Color.Transparent,
                            unfocusedBorderColor = Color.Transparent,
                            cursorColor = colors.primary,
                        ),
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .focusRequester(editorFocus),
                    )

                    // Quoted note under the text, as on iOS. Capped so a long
                    // quote can't squeeze the editor shut.
                    quotedNote?.let { qNote ->
                        QuotedNoteCard(
                            note = qNote,
                            profile = quotedProfile,
                            onClick = { /* non-interactive in compose */ },
                            modifier = Modifier
                                .padding(top = 12.dp, bottom = 8.dp)
                                .heightIn(max = 280.dp)
                                .clip(RoundedCornerShape(8.dp)),
                        )
                    }
                }
            }
        }

        // Docked above the keyboard.
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 16.dp, end = 16.dp, top = 4.dp, bottom = 8.dp),
        ) {
            // :emoji suggestions
            if (emojiSuggestions.isNotEmpty()) {
                EmojiSuggestions(
                    results = emojiSuggestions,
                    onSelect = { emoji ->
                        viewModel.insertEmojiSuggestion(emoji)?.let { (newText, caret) ->
                            textFieldValue = TextFieldValue(newText, TextRange(caret))
                        }
                    },
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }

            // @mention suggestions
            if (mentionResults.isNotEmpty()) {
                MentionSuggestions(
                    results = mentionResults,
                    onSelect = { profile ->
                        viewModel.insertMention(profile)?.let { (newText, caret) ->
                            textFieldValue = TextFieldValue(newText, TextRange(caret))
                        }
                    },
                    modifier = Modifier.padding(bottom = 8.dp),
                )
            }

            // Attachment grid preview
            if (attachments.isNotEmpty()) {
                AttachmentGrid(
                    attachments = attachments,
                    uploads = draft.uploads,
                    onRemove = { viewModel.removeAttachment(it) },
                    onMove = { from, to -> viewModel.moveAttachment(from, to) },
                    modifier = Modifier.padding(bottom = 4.dp)
                )
                UploadServersLink(uploadServers, onOpenMediaServers, Modifier.padding(bottom = 8.dp))
            }

            // Upload progress
            uploadMessage?.let { message ->
                if (isUploading) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(bottom = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = colors.primary
                        )
                        Text(
                            text = message,
                            color = SecondaryText,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium
                        )
                    }
                }
            }

            ComposeSignerRetryLine(isPublishing)
            // Error message
            if (isSignerPostFailure(error)) {
                ComposeSignerFailure(error.orEmpty(), onTryAgain = { viewModel.publish(onPublished) }, onKeepEditing = viewModel::clearError)
            } else error?.let { errMsg ->
                Surface(
                    color = ErrorRed.copy(alpha = 0.1f),
                    shape = RoundedCornerShape(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Text(
                        text = errMsg,
                        color = ErrorRed,
                        fontSize = 14.sp,
                        modifier = Modifier.padding(12.dp),
                    )
                }
                Spacer(Modifier.height(8.dp))
            }

            PlainRefBar(textFieldValue.text, isShown = !isPublishing && !previewing, onShow = { code ->
                textFieldValue = textFieldValue.showingPost(code)
                viewModel.onContentChanged(textFieldValue.text, textFieldValue.selection.start)
            })

            // Media buttons footer
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                // Photo/Video: one picker for both. Long-press for "Pick from
                // your media" (files already on your servers), which used to
                // be its own button at the far end (iOS photoVideoButton).
                ComposePhotoVideoButton(
                    enabled = !attachmentLimitReached && !isPublishing,
                    onPick = {
                        viewModel.pickerOpening()
                        mediaPickerLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
                        )
                    },
                    onPickFromServers = { viewModel.setShowBlossomPicker(true) },
                )

                // Paste from clipboard button
                IconButton(
                    onClick = { viewModel.handlePasteFromClipboard() },
                    modifier = Modifier
                        .size(40.dp)
                        .background(colors.primary.copy(alpha = 0.1f), CircleShape),
                    enabled = !attachmentLimitReached && !isPublishing
                ) {
                    Icon(
                        imageVector = ImageVector.vectorResource(R.drawable.ic_magic_paste),
                        contentDescription = "Paste from clipboard",
                        tint = colors.primary,
                        modifier = Modifier.size(20.dp)
                    )
                }

                // GIF picker (nostr.build), after paste as on iOS (photo,
                // video, paste, GIF). Hidden when this build has no API
                // key: a picker that finds nothing must not ship.
                if (com.nostrvault.data.gif.NostrBuildGifs.isConfigured) {
                    IconButton(
                        onClick = { showGifPicker = true },
                        enabled = !fetchingGif && !attachmentLimitReached && !isPublishing,
                        modifier = Modifier
                            .size(40.dp)
                            .background(colors.primary.copy(alpha = 0.1f), CircleShape),
                    ) {
                        if (fetchingGif) {
                            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = colors.primary)
                        } else {
                            // One line, never squeezed to "…" (iOS read as a 3-dot button).
                            Text("GIF", color = colors.primaryText, fontSize = 11.sp, fontWeight = FontWeight.Black, maxLines = 1, softWrap = false)
                        }
                    }
                }

                // Meme: write on an Imgflip template or a GIF (iOS Meme button).
                IconButton(
                    onClick = { showMemeSheet = true },
                    enabled = !attachmentLimitReached && !isPublishing,
                    modifier = Modifier
                        .size(40.dp)
                        .background(colors.primary.copy(alpha = 0.1f), CircleShape),
                ) {
                    Icon(
                        imageVector = Icons.Default.Subtitles,
                        contentDescription = "Meme",
                        tint = colors.primary,
                        modifier = Modifier.size(20.dp)
                    )
                }

                Spacer(Modifier.weight(1f))

                // Your media (Blossom) keeps its own button on the right too
                // (iOS #3988); the Photo/Video long-press menu still has it.
                IconButton(
                    onClick = { viewModel.setShowBlossomPicker(true) },
                    enabled = !attachmentLimitReached && !isPublishing,
                    modifier = Modifier
                        .size(40.dp)
                        .background(colors.primary.copy(alpha = 0.1f), CircleShape),
                ) {
                    Icon(
                        imageVector = NostrVaultIcons.Blossom,
                        contentDescription = "Your media",
                        tint = colors.primary,
                        modifier = Modifier.size(20.dp)
                    )
                }

                // Emoji: opens the panel below; while it is open, back to the keyboard.
                IconButton(
                    onClick = {
                        if (showEmojiPanel) {
                            showEmojiPanel = false
                            runCatching { editorFocus.requestFocus() }
                            keyboard?.show()
                        } else {
                            keyboard?.hide()
                            showEmojiPanel = true
                        }
                    },
                    modifier = Modifier
                        .size(40.dp)
                        .background(colors.primary.copy(alpha = 0.1f), CircleShape),
                ) {
                    Icon(
                        imageVector = if (showEmojiPanel) Icons.Default.Keyboard else Icons.Default.EmojiEmotions,
                        contentDescription = if (showEmojiPanel) "Show keyboard" else "Add emoji",
                        tint = colors.primary,
                        modifier = Modifier.size(20.dp)
                    )
                }

            }

            if (showEmojiPanel) {
                ComposeEmojiPanel(
                    viewModel = viewModel,
                    onPick = { pick ->
                        val (newText, caret) = viewModel.insertPanelEmoji(pick, textFieldValue.selection.start)
                        textFieldValue = TextFieldValue(newText, TextRange(caret))
                    },
                    onSearchFocusChange = { emojiSearchFocused = it },
                )
            }
        }
        }
    }

    // Blossom media picker sheet
    if (showBlossomPicker) {
        BlossomMediaPickerSheet(
            onDismiss = { viewModel.setShowBlossomPicker(false) },
            onSelect = { item -> viewModel.addBlossomMedia(item) },
            loadItems = viewModel::loadBlossomMediaItems,
        )
    }

    // In-composer account quick-switch
    if (showAccountSwitcher) {
        AccountSwitcherSheet(
            accounts = accounts,
            onSelectAccount = { npub ->
                viewModel.switchAccount(npub)
                showAccountSwitcher = false
            },
            onDismiss = { showAccountSwitcher = false },
        )
    }
}

/** iOS ComposeView.replyHeader: who you are answering and what they said. */
@Composable
private fun ComposeReplyHeader(
    parent: com.nostrvault.data.model.FeedNote,
    name: String,
    pictureUrl: String?,
    preview: String,
    modifier: Modifier = Modifier,
) {
    val accent = LocalNostrVaultColors.current.primary
    Row(
        modifier = modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
            .clip(RoundedCornerShape(12.dp))
            .background(accent.copy(alpha = 0.05f))
            .border(1.dp, accent.copy(alpha = 0.15f), RoundedCornerShape(12.dp))
            .padding(12.dp),
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            AvatarImage(url = pictureUrl, pubkey = parent.pubkey, size = 32.dp, displayName = name)
            Box(
                Modifier
                    .width(2.dp)
                    .weight(1f)
                    .background(accent.copy(alpha = 0.3f)),
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(
                text = "Replying to $name...",
                color = SecondaryText,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
            )
            // A note that is nothing but a quote strips to empty; the line
            // above already carries the context.
            if (preview.isNotEmpty()) {
                Text(
                    text = preview,
                    color = SecondaryText.copy(alpha = 0.7f),
                    fontSize = 13.sp,
                    maxLines = 3,
                    overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                    modifier = Modifier.padding(bottom = 4.dp),
                )
            }
        }
    }
}
