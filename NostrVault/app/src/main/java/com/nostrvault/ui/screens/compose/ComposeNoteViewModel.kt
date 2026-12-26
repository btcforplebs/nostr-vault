package com.nostrvault.ui.screens

import com.nostrvault.ui.screens.groups.GroupMediaSender
import com.nostrvault.service.isReadOnlyAccount
import com.nostrvault.service.readsForeignUri
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.model.Draft
import com.nostrvault.data.model.DraftRelays
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.MediaUploadOutcomeMessage
import com.nostrvault.data.model.NoteTagging
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.data.model.QueuedMediaPost
import com.nostrvault.data.model.stoppedIfRefused
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.service.BlossomService
import com.nostrvault.service.DraftService
import com.nostrvault.service.FeedService
import com.nostrvault.service.MediaPostQueue
import com.nostrvault.service.NostrService
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.PendingPostManager
import com.nostrvault.ui.components.AccountInfo
import com.nostrvault.ui.components.buildAccountInfos
import com.nostrvault.ui.notification.ErrorStyle
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.screens.compose.PastedMediaUrl
import com.nostrvault.ui.theme.*
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import com.nostrvault.data.gif.GifCache
import javax.inject.Inject

@HiltViewModel
class ComposeNoteViewModel @Inject constructor(
    internal val nostrService: NostrService,
    internal val feedService: FeedService,
    private val pendingPostManager: PendingPostManager,
    private val draftService: DraftService,
    internal val blossomService: BlossomService,
    internal val configStore: ConfigStore,
    private val mediaPostQueue: MediaPostQueue,
    private val notificationManager: NotificationManager,
    private val blossomPickerMedia: BlossomPickerMedia,
    internal val emojiPalette: com.nostrvault.data.local.EmojiPaletteStore,
    internal val emojiList: com.nostrvault.service.EmojiListRepository,
    @ApplicationContext internal val context: Context,
    savedStateHandle: SavedStateHandle,
) : ViewModel() {

    internal val replyToNoteId: String? = savedStateHandle["replyTo"]
    private val quoteToNoteId: String? = savedStateHandle["quoteTo"]
    private val resumeDraftId: String? = savedStateHandle["draftId"]
    /** Text to start with, e.g. a song shared from the music player. */
    private val initialText: String? = savedStateHandle["text"]

    /** Stable draft ID for this compose session. */
    internal val draftId: String = resumeDraftId ?: java.util.UUID.randomUUID().toString()
    private var autoSaveJob: Job? = null
    /** Posted or discarded: leaving must not send the draft to the relay again. */
    private var draftSessionClosed = false
    private val draftSyncGate = DraftSyncGate()
    /** Typed since the last device save. Not [autoSaveJob]: onCleared runs after viewModelScope is cancelled. */
    private var hasUnsavedEdit = false

    /**
     * True once the composer screen is gone. A send keeps running after that
     * (see [publish]), but must not pop whatever screen is showing now, and
     * reports a failure as a banner since nobody sees this screen's error.
     */
    @Volatile private var screenGone = false

    internal val _content = MutableStateFlow("")
    val content = _content.asStateFlow()

    private val _isPublishing = MutableStateFlow(false)
    val isPublishing = _isPublishing.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error = _error.asStateFlow()

    /** Display name of the author being replied to (for UI hint). */
    private val _replyingToName = MutableStateFlow<String?>(null)
    val replyingToName = _replyingToName.asStateFlow()

    /** The note being answered, for the reply header (iOS ComposeView.replyHeader). */
    private val _replyParent = MutableStateFlow<FeedNote?>(null)
    val replyParent = _replyParent.asStateFlow()
    private val _replyParentPicture = MutableStateFlow<String?>(null)
    val replyParentPicture = _replyParentPicture.asStateFlow()
    /** The parent's text as shown everywhere else: mentions named, media and quote refs out. */
    private val _replyParentPreview = MutableStateFlow("")
    val replyParentPreview = _replyParentPreview.asStateFlow()

    /** The quoted note and its author profile (for preview card). */
    private val _quotedNote = MutableStateFlow<FeedNote?>(null)
    val quotedNote = _quotedNote.asStateFlow()

    private val _quotedProfile = MutableStateFlow<FeedProfile?>(null)
    val quotedProfile = _quotedProfile.asStateFlow()

    internal val _attachments = MutableStateFlow<List<Attachment>>(emptyList())
    val attachments = _attachments.asStateFlow()

    private val _isUploading = MutableStateFlow(false)
    val isUploading = _isUploading.asStateFlow()

    internal val _uploadMessage = MutableStateFlow<String?>(null)
    val uploadMessage = _uploadMessage.asStateFlow()

    /**
     * Uploads start when a photo is picked (ComposeNoteUploads). Their scope is
     * not viewModelScope: a post waiting on them keeps going after the screen
     * closes, like the send itself. Cancelled when the composer closes unsent.
     */
    private val uploadScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO)
    /** Deletes of dropped uploads; never cancelled, so they finish after the screen closes. */
    private val cleanupScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.IO)
    /** "Discard": the text is not kept, so none of its links are either. */
    private var textDiscarded = false
    /**
     * Post was tapped in this session. From then on closing deletes nothing:
     * the photos may be in a posted or queued note, with their links at the
     * end where the text does not show them (Tron, PR #1511).
     */
    @Volatile internal var postTapped = false
    /** This Post's re-uploads, old link to new (null: none yet), for [textAfterRelinks]. */
    internal val relinks = java.util.concurrent.CopyOnWriteArrayList<Pair<String, String?>>()
    internal val uploads = ComposeNoteUploads(
        scope = uploadScope,
        send = { attachment, skipOutside, signAs, onProgress -> uploadSend(attachment, skipOutside, signAs, onProgress) },
        activeAccount = { nostrService.lockPostingAccount() },
        hostedMedia = { hostedMedia(it) },
        outsideServers = { outsideServers() },
    )
    /** Where each placed photo's link goes in, valid for [anchorText]. */
    internal val _anchors = MutableStateFlow<Map<String, Int>>(emptyMap())
    internal var anchorText = ""

    /** The note being written, in one piece: text, photos, uploads, placements. */
    val draft: StateFlow<ComposeNoteDraft> =
        combine(_content, _attachments, uploads.states, _anchors) { text, attachments, states, anchors ->
            ComposeNoteDraft(text, attachments, states, anchors)
        }.stateIn(viewModelScope, SharingStarted.Eagerly, ComposeNoteDraft())

    /** Where attached media is uploaded: the outside media servers. */
    val uploadServers: StateFlow<List<String>> = configStore.config.map { it.activeBlossomMirrors }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.activeBlossomMirrors)

    /** All accounts (owner + added) with resolved name/avatar, for the in-composer switcher. */

    val accounts: StateFlow<List<AccountInfo>> =
        combine(configStore.config, nostrService.profiles) { config, profiles ->
            buildAccountInfos(config, profiles, includeWhitelisted = false)
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    /** The currently active account (for the composer avatar). */
    val activeAccount: StateFlow<AccountInfo?> =
        accounts.map { list -> list.firstOrNull { it.isActive } }
            .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    fun switchAccount(npub: String) {
        viewModelScope.launch { configStore.switchActiveAccount(npub) }
    }

    private val _showBlossomPicker = MutableStateFlow(false)
    val showBlossomPicker = _showBlossomPicker.asStateFlow()

    // :emoji autocomplete state (NIP-30), see ComposeNoteViewModelEmoji.kt
    internal val _emojiSuggestions = MutableStateFlow<List<com.nostrvault.service.CustomEmoji>>(emptyList())
    val emojiSuggestions = _emojiSuggestions.asStateFlow()
    internal var emojiQuery: ComposeEmoji.Query? = null

    // @mention autocomplete state
    internal val _mentionResults = MutableStateFlow<List<FeedProfile>>(emptyList())
    val mentionResults = _mentionResults.asStateFlow()

    /** Char offsets of the active `@query` token in `content` (start = the `@`). */
    internal var mentionStartOffset: Int? = null
    internal var mentionEndOffset: Int? = null

    /** The query of the mention currently being edited, and its debounced relay search. */
    internal var currentMentionQuery: String? = null
    internal var mentionSearchJob: Job? = null
    /** The off-main ranking of the cache for the current @query. */
    internal var mentionFilterJob: Job? = null

    /**
     * Maps an inserted display token (e.g. "@Alice") → hex pubkey. The editor shows
     * `@name` for readability; tokens are converted back to `nostr:npub…` at publish
     * and draft-save time so published notes stay interoperable.
     */
    internal val mentionMap = mutableMapOf<String, String>()

    val isReply: Boolean get() = replyToNoteId != null

    val isQuote: Boolean get() = quoteToNoteId != null

    /**
     * The note this quote cites. Resolved through [FeedService.quoteTarget] so
     * quoting a repost cites the original's id and author, not the reposter.
     */
    internal fun quoteTarget(): FeedNote? = quoteToNoteId?.let { feedService.quoteTarget(it) }

    /** The event id the quote cites (also what a draft stores). */
    internal fun quoteCitedId(): String? = quoteTarget()?.id ?: quoteToNoteId

    /**
     * Whether this composer was opened to resume an existing draft. When true the
     * draft-picker badge is hidden (matching iOS, which only offers the picker on a
     * fresh compose, not while editing a draft).
     */
    val isEditingExistingDraft: Boolean get() = resumeDraftId != null

    /** All saved drafts for the active account, backing the in-composer picker. */
    val drafts: StateFlow<List<Draft>> = draftService.drafts

    /** The draft this composer reopened, as saved: names the notes it answers or quotes. */
    internal val resumedDraft: Draft? = resumeDraftId?.let { draftService.findDraft(it) }

    /**
     * The post goes only to these relays (ComposeRelaysTarget): the opened
     * draft's, else the Relays feed's this composer was started from. Null is
     * an ordinary post; empty is one that can't be sent.
     */
    private val _targetRelays = MutableStateFlow(
        DraftRelays.effective(resumedDraft?.targetRelays, ComposeRelaysTarget.parse(savedStateHandle["relays"])),
    )
    val targetRelays: StateFlow<List<String>?> = _targetRelays.asStateFlow()

    /**
     * [targetRelays] now. A copy from another device can name this draft's
     * relays while the composer is open. Once known they stay: a switch of
     * account hides the draft, and must not widen the post.
     */
    internal fun chosenRelays(): List<String>? {
        drafts.value.firstOrNull { it.id == draftId }?.targetRelays?.let { _targetRelays.value = it }
        return _targetRelays.value
    }

    init {
        initialText?.takeIf { it.isNotBlank() }?.let { _content.value = it }
        followEditsWithPlacements()
        viewModelScope.launch { drafts.collect { chosenRelays() } }
        // Start waking sleeping mirror hosts (e.g. the Mac relay) now, so
        // they're reachable by the time the user hits Post.
        blossomService.prewarmMirrors()
        // Drafts saved on another device show in the picker (iOS: ComposeView.onAppear).
        draftService.refreshFromRelay()

        // Restore content from a resumed draft
        resumedDraft?.let { _content.value = convertNostrToMentions(it.content) }

        if (replyToNoteId != null) {
            // Replying to a repost answers the note it carries, and its author.
            // A resumed draft's parent may not be loaded: fetch it for the header.
            feedService.quoteTarget(replyToNoteId)?.let(::showReplyParent)
                ?: whenLoaded(replyToNoteId, ::showReplyParent)
        }
        // nostr: reference is appended to content at publish time, not pre-populated
        quoteToNoteId?.let(::loadQuoted)
    }

    private fun showReplyParent(parentNote: FeedNote) {
        val profiles = nostrService.profiles.value
        val profile = profiles[parentNote.pubkey]
        _replyingToName.value = profile?.bestName ?: parentNote.pubkey.take(8)
        _replyParent.value = parentNote
        _replyParentPicture.value = profile?.pictureURL
        _replyParentPreview.value = com.nostrvault.ui.components.NostrMentions
            .toPlainText(parentNote.content, profiles, parentNote.mediaURLs.toSet())
            .trim()
    }

    internal fun showQuoted(quoted: FeedNote?) {
        _quotedNote.value = quoted
        _quotedProfile.value = quoted?.let { nostrService.profiles.value[it.pubkey] }
    }

    fun setContent(text: String) {
        _content.value = text
        scheduleDraftSave()
    }

    /**
     * Called on every text edit with the new text and the caret offset. Updates
     * the draft and recomputes the @mention query at the caret (which may be
     * anywhere in the text, not just at the end).
     */
    fun onContentChanged(text: String, caret: Int) {
        _content.value = text
        scheduleDraftSave()
        updateMentionQuery(text, caret)
        updateEmojiQuery(text, caret)
    }

    /**
     * Replaces the active `@query` token (which may be mid-text) with a readable
     * `@name` display token and returns the new (text, caret) for the UI to apply.
     * The token is converted back to `nostr:npub…` at publish/draft-save time.
     */
    fun insertMention(profile: FeedProfile): Pair<String, Int>? {
        val token = mentionToken(profile.rawBestName, profile.pubkey)
        val replacement = "$token "
        val text = _content.value
        val start = mentionStartOffset
        val end = mentionEndOffset

        val newText: String
        val newCaret: Int
        if (start != null && end != null && start <= end && end <= text.length) {
            newText = text.substring(0, start) + replacement + text.substring(end)
            newCaret = start + replacement.length
        } else {
            // Fallback: append at the end.
            newText = if (text.isEmpty() || text.endsWith(" ") || text.endsWith("\n")) {
                text + replacement
            } else {
                "$text $replacement"
            }
            newCaret = newText.length
        }

        mentionMap[token] = profile.pubkey
        _content.value = newText
        scheduleDraftSave()
        clearMention()
        return newText to newCaret
    }

    /**
     * Adds as many of [uris] as still fit.
     *
     * The old guard compared the *existing* count against the cap once per
     * picked item, so it never saw the ones it had just accepted — picking four
     * while three were attached produced seven. The picker's own `maxItems` is
     * no help either: it has to be at least 2 or it throws, so the cap is
     * enforced here, on the result.
     */
    fun addAttachments(uris: List<Uri>, caret: Int? = null) {
        val room = MAX_ATTACHMENTS - _attachments.value.size
        if (room <= 0) {
            _error.value = "A note can carry $MAX_ATTACHMENTS attachments."
            return
        }
        val newAttachments = uris.take(room).map { uri ->
            val mimeType = context.contentResolver.getType(uri) ?: "application/octet-stream"
            val isVideo = mimeType.startsWith("video/")
            Attachment(uri = uri, mimeType = mimeType, isVideo = isVideo)
        }
        if (uris.size > room) {
            _error.value = "A note can carry $MAX_ATTACHMENTS attachments."
        }
        attach(newAttachments, caret)
    }

    /** "Save to my Blossom" in the GIF picker (iOS saveGifsToBlossom). */
    val saveGifsToBlossom: StateFlow<Boolean> = configStore.config
        .map { it.saveGifsToBlossom }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), configStore.config.value.saveGifsToBlossom)

    fun setSaveGifsToBlossom(on: Boolean) {
        configStore.update { it.copy(saveGifsToBlossom = on) }
    }

    /** A picked GIF, a pasted link or a file on your own network is downloading: one at a time, and Post waits for it (iOS isFetchingGif). */
    private val _isFetchingGif = MutableStateFlow(false)
    val isFetchingGif: StateFlow<Boolean> = _isFetchingGif.asStateFlow()

    /**
     * A picked nostr.build GIF: its link goes into the text, or with "Save to
     * my Blossom" on it is downloaded and attached, so posting uploads it to
     * your own Blossom servers like any photo. iOS: ComposeView.attachGif.
     */
    fun pickGif(gif: com.nostrvault.data.gif.NostrBuildGif) {
        if (!saveGifsToBlossom.value) {
            val text = _content.value
            val sep = if (text.isEmpty() || text.endsWith("\n") || text.endsWith(" ")) "" else "\n"
            setContent(text + sep + gif.url)
            return
        }
        if (_attachments.value.size >= MAX_ATTACHMENTS) {
            _error.value = "A note can carry $MAX_ATTACHMENTS attachments."
            return
        }
        if (_isFetchingGif.value) return
        _isFetchingGif.value = true
        viewModelScope.launch {
            try {
                val (bytes, mime) = com.nostrvault.data.gif.NostrBuildGifs.download(gif.url)
                val file = withContext(Dispatchers.IO) {
                    GifCache.newFile(context.cacheDir, mime).apply { writeBytes(bytes) }
                }
                if (_attachments.value.size < MAX_ATTACHMENTS) {
                    attach(listOf(Attachment(uri = Uri.fromFile(file), mimeType = mime)))
                } else {
                    file.delete()
                }
            } catch (e: Exception) {
                _error.value = "Could not fetch GIF: ${e.message ?: "unknown error"}"
            } finally {
                _isFetchingGif.value = false
            }
        }
    }

    fun removeAttachment(id: String) {
        // Post is waiting on this photo's upload: what was tapped is what posts.
        if (_isPublishing.value) return
        val removed = _attachments.value.firstOrNull { it.id == id }
        // Its link, if it was already placed in the text, goes with it, and
        // its fresh upload is deleted from the outside servers.
        val now = ComposeNoteDraft(_content.value, _attachments.value, uploads.states.value)
        now.linkToRemove(id)?.let { url ->
            _content.value = ComposeNoteDraft.removeLink(_content.value, url)
        }
        val active = nostrService.lockPostingAccount()
        now.uploadToDelete(id, active.hex)?.let { deleteUnused(listOf(it), cleanupScope, active) }
        uploads.cancel(id)
        rebaseAnchors()
        _anchors.value = _anchors.value - id
        removed?.let { GifCache.deleteIfOwned(it.uri, context.cacheDir) }
        _attachments.value = _attachments.value.filter { it.id != id }
    }

    /** The downloaded GIFs behind [attachments]; the upload has its own copy by now. */
    private fun deleteGifCopies(attachments: List<Attachment>) {
        attachments.forEach { GifCache.deleteIfOwned(it.uri, context.cacheDir) }
    }

    /** Leaving without posting: drafts keep only text, so the GIF copies have no further use. */
    override fun onCleared() {
        screenGone = true
        syncDraftToRelay()
        // Closed without ever tapping Post: what was uploaded and is not in a
        // kept draft comes off the servers. After Post, never.
        val active = nostrService.lockPostingAccount()
        closeCleanup(active.hex)?.let { deleteUnused(it, cleanupScope, active) }
        // A send still running reads these; it deletes them when it ends.
        if (!_isPublishing.value) {
            uploads.cancelAll()
            uploadScope.cancel()
            deleteGifCopies(_attachments.value)
        }
        super.onCleared()
    }

    /** What closing now deletes from the outside servers; null once Post was tapped. */
    internal fun closeCleanup(activeHex: String): List<QueuedMediaPost.Media>? {
        if (postTapped || _isPublishing.value) return null
        val kept = if (textDiscarded) "" else _content.value
        return ComposeNoteDraft(_content.value, _attachments.value, uploads.states.value).unusedUploads(kept, activeHex)
    }

    /** The media servers whose links others can open. */
    private fun outsideServers(): List<String> =
        configStore.config.value.activeBlossomMirrors.filterNot { com.nostrvault.relay.isPrivateNetworkURL(it) }

    /** One photo's upload; a seam so tests can stand in for the network. */
    internal var uploadSend: suspend (Attachment, Boolean, PostingAccount.Lock, (Float) -> Unit) -> ComposeNoteUpload =
        { attachment, skipOutside, signAs, onProgress -> uploadOne(attachment, skipOutside, signAs, onProgress) }

    fun setShowBlossomPicker(show: Boolean) {
        _showBlossomPicker.value = show
    }

    /**
     * Attaches media picked from the relay picker. It shows in the attachment
     * strip like a fresh upload; posting publishes its existing URL with an
     * `imeta` and does not upload it again. One that only this phone or your own
     * network has is uploaded like a photo from the phone.
     */
    fun addBlossomMedia(item: BlossomMediaItem) {
        _showBlossomPicker.value = false
        if (_attachments.value.any { it.sha256 == item.sha256 }) return
        if (_attachments.value.size >= MAX_ATTACHMENTS) {
            _error.value = "A note can carry $MAX_ATTACHMENTS attachments."
            return
        }
        val copy = item.localFile?.takeIf { it.exists() }
        // Nobody else can open this phone's or your home network's link, so the file itself goes up with the post.
        val private = GroupMediaSender.onlyYouCanOpen(item.displayUrl)
        if (private && copy == null) {
            if (GroupMediaSender.isLoopback(item.displayUrl)) {
                _error.value = GroupMediaSender.DEVICE_ONLY
                return
            }
            fetchThen({ it.message ?: GroupMediaSender.FETCH_FAILED }) {
                val file = File.createTempFile("vault_pick_", ".tmp", context.cacheDir)
                GroupMediaSender.fetchCopy(item.displayUrl, item.sha256, file)
                val fetched = item.copy(localFile = file);
                { addBlossomMedia(fetched) }
            }
            return
        }
        val mime = blobMimeType(item.mimeType, item.localFile?.name ?: item.displayUrl)
        attach(listOf(Attachment(
            uri = copy?.let { Uri.fromFile(it) } ?: Uri.parse(item.displayUrl),
            mimeType = mime ?: when {
                item.isVideo -> "video/*"
                item.isAudio -> "audio/*"
                else -> "image/*"
            },
            isVideo = item.isVideo,
            hostedUrl = item.displayUrl.takeUnless { private },
            sha256 = item.sha256,
            localFile = item.localFile,
            byteCount = item.size,
        )))
    }

    fun handlePasteFromClipboard() {
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        val clipData = clipboard?.primaryClip
        if (clipData != null && clipData.itemCount > 0) {
            val item = clipData.getItemAt(0)

            // Try URI first (images copied from gallery)
            item.uri?.let { uri ->
                // Another app may have put it there: never one of our own files.
                if (!context.readsForeignUri(uri)) {
                    notificationManager.showError(com.nostrvault.service.FOREIGN_URI_REFUSED)
                    return
                }
                if (_attachments.value.size < MAX_ATTACHMENTS) {
                    addAttachments(listOf(uri))
                    return
                }
            }

            // Try text (could be a media URL)
            item.text?.toString()?.trim()?.let { text ->
                if (text.startsWith("http://") || text.startsWith("https://")) {
                    // Check if it's a media URL
                    val ext = text.substringAfterLast('.', "").lowercase()
                    val isMediaUrl = ext in listOf("jpg", "jpeg", "png", "gif", "webp", "mp4", "mov", "webm")
                    if (isMediaUrl && _attachments.value.size < MAX_ATTACHMENTS) {
                        // Download and add as attachment
                        downloadAndAttachUrl(text)
                        return
                    }
                }
                _error.value = "Clipboard does not contain an image or media URL"
            }
        } else {
            _error.value = "Clipboard is empty"
        }
    }

    /**
     * Downloads with [fetch] and then runs what it returns, which attaches it. One at a time, and Post waits
     * ([isFetchingGif]), so nothing still on its way is left out of the post without a word.
     */
    private fun fetchThen(failed: (Exception) -> String, fetch: suspend () -> () -> Unit) {
        if (_isFetchingGif.value) {
            _error.value = "The last one is still downloading. Try again in a moment."
            return
        }
        _isFetchingGif.value = true
        viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) { fetch() }()
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                _error.value = failed(e)
            } finally {
                _isFetchingGif.value = false
            }
        }
    }

    private fun downloadAndAttachUrl(url: String) = fetchThen({ "Failed to download media from URL: ${it.message}" }) {
        val tempFile = File.createTempFile("clipboard_", ".tmp", context.cacheDir)
        val mimeType = try {
            PastedMediaUrl.download(url, tempFile)
        } catch (e: Exception) {
            tempFile.delete()
            throw e
        };
        { attach(listOf(Attachment(uri = Uri.fromFile(tempFile), mimeType = mimeType, isVideo = mimeType.startsWith("video/")))) }
    }

    /** The owner's media for the relay picker; see [BlossomPickerMedia]. */
    suspend fun loadBlossomMediaItems(): List<BlossomMediaItem> = blossomPickerMedia.load()

    /** Closing now should ask "Save this note as a draft?" (iOS handleCancelTapped). */
    fun shouldAskToSaveDraft(): Boolean = composeNeedsDraftPrompt(_content.value, _attachments.value.size)

    /** What "Save Draft" can't keep now: a photo whose upload isn't done has no link to save. Null when it keeps all. */
    fun leftOutOfDraft(): String? =
        composeLeftOutOfDraft(draftNow().let { d -> d.attachments.count { d.hostedUrl(it) == null } }, draftHasSomething())

    /** Whether "Save Draft" has words or a finished photo to keep. */
    fun draftHasSomething(): Boolean = draftNow().previewBody().isNotBlank()

    private fun draftNow() = ComposeNoteDraft(_content.value, _attachments.value, uploads.states.value)

    /** "Save Draft": write the draft now, photos as their links, rather than waiting on the debounce. Leaving syncs it. */
    fun saveDraftNow() {
        autoSaveJob?.cancel()
        _content.value = draftNow().previewBody()
        saveDraftLocally()
    }

    /** "Discard": drop the pending autosave and any draft this session wrote or resumed. */
    fun discardDraft() {
        autoSaveJob?.cancel()
        draftSessionClosed = true
        textDiscarded = true
        draftService.deleteDraft(draftId)
    }

    /**
     * Typing saves the draft on the device only. The relay copy (a signed
     * kind 31234) goes once, when the composer is left or the app goes to the
     * background, so the signer isn't asked on every pause.
     */
    internal fun scheduleDraftSave() {
        hasUnsavedEdit = true
        autoSaveJob?.cancel()
        autoSaveJob = viewModelScope.launch {
            delay(2000) // 2-second debounce
            saveDraftLocally()
        }
    }

    private fun saveDraftLocally() {
        hasUnsavedEdit = false
        val text = _content.value
        if (text.isBlank()) return
        draftService.saveDraft(draftOf(convertMentionsToNostr(text)), syncToRelay = false)
    }

    /** A photo or video picker is about to open: the stop it causes isn't leaving. */
    fun pickerOpening() = draftSyncGate.pickerOpening()

    fun onComposerStarted() = draftSyncGate.started()

    /** Backgrounded: sync the draft, unless a picker from this screen is what stopped it. */
    fun onComposerStopped() {
        if (draftSyncGate.syncOnStop()) syncDraftToRelay()
    }

    /** Leaving or backgrounding: the latest text to the device, then one relay sync if it changed. */
    fun syncDraftToRelay() {
        if (draftSessionClosed) return
        // Only an edit the debounce hasn't saved yet: a fresh save would queue
        // an unchanged draft for a second sign.
        if (hasUnsavedEdit) {
            autoSaveJob?.cancel()
            saveDraftLocally()
        }
        draftService.syncDraft(draftId)
    }

    fun publish(onPublished: () -> Unit) {
        if (_isFetchingGif.value) return
        val text = _content.value.trim()
        if (text.isBlank() && _attachments.value.isEmpty()) return
        // Before the draft save and any upload; the text stays in the box.
        if (com.nostrvault.util.SecretKeyLeak.containsSecretKey(text)) {
            _error.value = com.nostrvault.util.SecretKeyLeak.MESSAGE
            return
        }

        // Meant for chosen relays, and none of them can be tried: say why,
        // never send it the ordinary way.
        val atTap = chosenRelays()
        atTap?.let(ComposeRelaysTarget::refusal)?.let {
            _error.value = it
            return
        }
        // What the composer showed at the tap is where this send goes. Another
        // device's copy landing later may still name relays for a post that had
        // none (never wider), but not change a list that was shown.
        val sendOnlyTo = { atTap ?: chosenRelays() }

        // The account this note is for, locked now: the signer reads whichever
        // account is active when it signs, after the media upload, and the
        // account can change in between (see PostingAccount).
        // This draft may still be sending from an earlier visit to the
        // composer (left mid-upload, then reopened from Drafts): a second
        // send would post the same note twice.
        // A read-only account (no key here) can sign neither the note nor its media.
        if (nostrService.isReadOnlyAccount()) {
            _error.value = READ_ONLY_ACCOUNT
            return
        }
        if (pendingPostManager.isSending(draftId)) {
            _error.value = ALREADY_SENDING
            notificationManager.showError(ALREADY_SENDING)
            return
        }

        val lock = nostrService.lockPostingAccount()
        postTapped = true

        // On disk before the send starts, so a crash or a killed app during
        // the upload leaves the text in Drafts. The draft goes once the post
        // does (iOS ComposeView.postNote does the same).
        // [sentVersion] is that save: the draft can be reopened from Drafts
        // and edited while this send runs, and those edits must outlive it.
        // Device only: the post itself is the one sign, and the draft goes when it does.
        autoSaveJob?.cancel()
        draftSessionClosed = true
        val sentVersion = if (text.isNotBlank()) {
            draftService.saveDraft(draftOf(convertMentionsToNostr(text)), syncToRelay = false).updatedAt
        } else {
            null
        }

        // Not viewModelScope: leaving the composer mid-send would cancel the
        // upload and the post with it. iOS keeps going after its sheet closes.
        pendingPostManager.launchSend(draftId) {
            _isPublishing.value = true
            _error.value = null
            try {
                // 1. Wait for the uploads still running (they started when each
                // photo was picked), then read the text: a link placed while
                // waiting is part of it.
                var uploadResult: AttachmentUploadResult? = null
                if (_attachments.value.isNotEmpty()) {
                    _isUploading.value = true
                    _uploadMessage.value = draft.value.unfinished.takeIf { it > 0 }?.let { waitingMessage(it) }
                    // Signed as the account this note posts as: anything another
                    // account uploaded goes up again as this one.
                    relinks.clear()
                    uploadResult = uploads.await(_attachments.value, lock)
                    _isUploading.value = false
                    _uploadMessage.value = null
                }
                // Placements land on the main thread; let any that just did run first.
                kotlinx.coroutines.yield()
                val postText = _content.value.trim().ifBlank { textAfterRelinks(text) }
                // Convert `@name` display tokens back to canonical `nostr:npub…` references.
                val baseContent = convertMentionsToNostr(postText)
                var finalContent = baseContent
                // NIP-92 descriptors, filled in as each upload lands. Published
                // as `imeta` tags so a reader can reserve the right box before
                // the bytes arrive and can read out what the media is.
                var mediaDescriptors: List<NoteTagging.MediaDescriptor> = emptyList()
                // The same attachments in queue form. Any with a null url are
                // saved on this device only; the post then waits in
                // MediaPostQueue instead of being cancelled.
                var queuedMedia: List<QueuedMediaPost.Media> = emptyList()
                var unreachableServers: List<String> = emptyList()
                if (uploadResult != null) {
                    when (val result = uploadResult) {
                        is AttachmentUploadResult.Failed -> {
                            reportSendError(result.message)
                            finishSend()
                            return@launchSend
                        }
                        is AttachmentUploadResult.Done -> {
                            queuedMedia = result.media
                            unreachableServers = result.unreachableServers
                        }
                    }

                    if (queuedMedia.all { it.url != null }) {
                        mediaDescriptors = queuedMedia.map { it.descriptor() }
                        // Append media URLs to content
                        // Placed links are in the text already; the rest go at the end.
                        mediaDescriptors.forEach { media ->
                            if (!finalContent.contains(media.url)) finalContent += "\n${media.url}"
                        }
                    }
                }

                // What Edit on the countdown banner brings back: the text and
                // the uploaded media's URLs (a draft keeps only text), but not
                // the quote's nostr: line, which publish appends again.
                val editableContent = finalContent

                // 2. Build tags. A reply to a NIP-22 comment is itself a
                // comment (kind 1111); everything else stays kind 1.
                val (replyTags, eventKind) = buildReplyTags()
                val tags = replyTags.toMutableList()
                var quoteSuffix: String? = null
                val quotedId = quoteCitedId()
                if (quotedId != null) {
                    // No relay hint: this app's relay, embedded or external,
                    // only ever runs on this phone (see normalizeExternalRelayURL),
                    // and naming it would point every other client at itself.
                    val quotedPubkey = quotedPubkey().orEmpty()
                    tags.add(listOf("q", quotedId, "", quotedPubkey))
                    if (quotedPubkey.isNotEmpty() && tags.none { it.size >= 2 && it[0] == "p" && it[1] == quotedPubkey }) {
                        tags.add(listOf("p", quotedPubkey))
                    }
                    val note1 = HavenBridge.hexToNote1(quotedId)
                    if (note1 != null) {
                        quoteSuffix = "\nnostr:$note1"
                        finalContent += "\nnostr:$note1"
                    }
                }

                // NIP-18: a `q` tag for each live stream the text quotes ("Share as a note").
                com.nostrvault.ui.screens.live.LiveStreamShare.quoteTags(baseContent).forEach { q ->
                    if (tags.none { it.size >= 2 && it[0] == "q" && it[1] == q[1] }) tags.add(q)
                }
                // NIP-18: `q` + author `p` for each song the text quotes ("Post about this").
                com.nostrvault.ui.screens.audio.NostrSongShare.quoteTags(baseContent).forEach { t ->
                    if (tags.none { it.size >= 2 && it[0] == t[0] && it[1] == t[1] }) tags.add(t)
                }
                // NIP-18: `q` + author `p` for each note1 / nevent pasted into the text.
                tags.addAll(pastedQuoteTags(baseContent, tags))

                // NIP-30: an `emoji` tag for each custom emoji the post uses.
                tags.addAll(customEmojiTags(baseContent))

                // Some media is only on this device: hand the post to the queue,
                // which sends it once an outside server takes the media. The
                // reply/quote/mention tags are kept; hashtags and imeta are
                // rebuilt from the final URLs by QueuedMediaPost.assembled(),
                // exactly as below.
                // The media queue posts the ordinary way later; a Relays-feed
                // post must never go anywhere but its relays, so it waits here.
                val onlyTo = sendOnlyTo()
                if (onlyTo != null && queuedMedia.any { it.url == null }) {
                    reportSendError(ComposeRelaysTarget.NEEDS_HOSTED_MEDIA)
                    finishSend()
                    return@launchSend
                }
                if (queuedMedia.any { it.url == null }) {
                    // Mentions read from the same text a direct post reads them
                    // from, minus the media lines (URLs carry no nostr: refs).
                    tags.addAll(extractMentionPTags(baseContent + (quoteSuffix ?: ""), tags))
                    withOutboxHints(tags, eventKind)
                    val queued = QueuedMediaPost(
                        accountNpub = lock.npub,
                        // The queue puts every link at the end itself, as before.
                        body = ComposeNoteDraft.withoutLinks(baseContent, queuedMedia.mapNotNull { it.url }),
                        media = queuedMedia,
                        quoteSuffix = quoteSuffix,
                        baseTags = tags,
                        kind = eventKind,
                    ).stoppedIfRefused(outsideServers())
                    mediaPostQueue.enqueue(queued)
                    // The queue now holds the post on disk; a draft too would
                    // offer to post it a second time.
                    autoSaveJob?.cancel()
                    draftService.deleteSentDraft(draftId, sentVersion)
                    // Every server refused or lost the file: it won't send itself, so say so.
                    if (queued.stoppedBy.isNotEmpty()) {
                        notificationManager.showError(MediaUploadOutcomeMessage.stopped(queued.stoppedBy), whole = true)
                    } else {
                        val macHost = configStore.config.value.macRelayHttpsURL
                            .takeIf { it.isNotEmpty() }?.let { hostOf(it) }
                        notificationManager.showError(
                            MediaUploadOutcomeMessage.queued(
                                hosts = unreachableServers.mapNotNull { hostOf(it) },
                                macHost = macHost,
                            ),
                            ErrorStyle.WARNING,
                        )
                    }
                    // Posted or queued: the upload kept its own copy, so the GIF copies go.
                    deleteGifCopies(_attachments.value)
                    finishSend()
                    if (!screenGone) onPublished()
                    return@launchSend
                }

                // 2b. Add p-tags for inline @mentions (nostr:npub/nprofile refs).
                tags.addAll(extractMentionPTags(finalContent, tags))
                // Where to find each note and person named (their first outbox).
                withOutboxHints(tags, eventKind)

                // 2c. NIP-24 `t` tags. Without these a note typed with #bitcoin
                // is invisible to hashtag feeds — including our own search,
                // which builds its trending list from `t` tags. Read from
                // finalContent so a hashtag inside a `nostr:` reference or a
                // media URL is excluded.
                tags.addAll(NoteTagging.hashtagTags(finalContent))

                // 2d. NIP-92 `imeta`, one per uploaded attachment, in content order.
                tags.addAll(NoteTagging.imetaTags(mediaDescriptors))

                // 3. Sign and publish — but not as an account switched to during
                // the upload: that would ask the new account's signer to sign it.
                val event = nostrService.signEventAsync(kind = eventKind, content = finalContent, tags = tags, lockedTo = lock)
                if (event != null) {
                    // Checked again here, on the main thread in the same turn that
                    // hands the note to PendingPostManager, so no switch can slip
                    // in between the check and the hand-off.
                    nostrService.requireStillPostingAs(lock, eventPubkey = event.pubkey)
                    val postedNote = FeedNote.fromEvent(
                        id = event.id,
                        pubkey = event.pubkey,
                        content = finalContent,
                        tags = tags,
                        createdAt = event.createdAt,
                        kind = eventKind,
                    )
                    // Optimistic insert: inject the note immediately so the thread
                    // view shows it before relay confirmation (mirrors iOS behavior).
                    // Not a Relays-feed post: it shows only once a picked relay took it.
                    if (sendOnlyTo() == null) feedService.emitOptimisticNote(postedNote)
                    val replyNote = replyToNoteId?.let { feedService.findNote(it) }
                    val quoteNote = quoteTarget()
                    // The draft lives until the post goes out, so Cancel on
                    // the banner keeps the text and Edit reopens it (iOS
                    // PendingPostManager.startPost(draftId:)).
                    autoSaveJob?.cancel()
                    val keptDraft = draftOf(editableContent, pubkey = event.pubkey).copy(targetRelays = sendOnlyTo())
                    pendingPostManager.startPost(
                        event = event,
                        content = editableContent,
                        replyTo = replyNote,
                        quoteTo = quoteNote,
                        draftId = draftId,
                        replyToId = replyToNoteId,
                        quoteToId = quoteToNoteId,
                        targetRelays = sendOnlyTo(),
                        onWithdrawn = { draftService.restoreWithdrawnDraft(keptDraft, sentVersion) },
                    ) { evt, onOutcome ->
                        // Asked again as it goes out: the countdown is long
                        // enough for another device's copy to arrive.
                        val relays = sendOnlyTo()
                        if (relays != null) {
                            ComposeRelaysTarget.send(
                                nostrService, evt, relays, postedNote, onOutcome,
                                onSent = { draftService.deleteSentDraft(keptDraft.id, sentVersion) },
                                onFailed = { notificationManager.showError(it) },
                            )
                            return@startPost
                        }
                        nostrService.postEvent(evt, onBroadcastOutcome = onOutcome)
                        // Out the door: its draft (an autosave, or one kept by
                        // an earlier Cancel) has no further use, unless it was
                        // edited again since the tap.
                        draftService.deleteSentDraft(keptDraft.id, sentVersion)
                    }
                    // Posted or queued: the upload kept its own copy, so the GIF copies go.
                    deleteGifCopies(_attachments.value)
                    finishSend()
                    if (!screenGone) onPublished()
                    return@launchSend
                } else {
                    Log.e("ComposeNote", "signEventAsync returned null for kind=$eventKind")
                    reportSendError("Failed to sign note")
                }
            } catch (e: PostingAccount.AccountChangedException) {
                // Keep the note: save it as a draft now (the debounced autosave
                // may not have run), and show a banner in case the switch closed
                // this screen.
                if (text.isNotBlank()) {
                    draftService.saveDraft(draftOf(convertMentionsToNostr(text)))
                }
                val message = if (text.isNotBlank()) PostingAccount.NOTE_MESSAGE else PostingAccount.MESSAGE
                notificationManager.showError(message)
                _error.value = message
            } catch (e: com.nostrvault.service.NIP46SignError) {
                // The remote signer didn't sign: the text stays, the draft is saved, Try Again is offered.
                reportSendError(com.nostrvault.service.SignerPostFailure.message(e.message))
            } catch (e: Exception) {
                Log.e("ComposeNote", "publish failed", e)
                reportSendError(e.message ?: "Failed to publish")
            }
            finishSend()
        }
    }

    companion object {
        internal fun waitingMessage(unfinished: Int): String =
            if (unfinished == 1) "Waiting for 1 upload to finish…" else "Waiting for $unfinished uploads to finish…"
        internal const val READ_ONLY_ACCOUNT =
            "This account can only read: there is no key for it here, so it can't post or upload. Switch to an account that can post."
        internal const val ALREADY_SENDING = "This note is still sending. It will show up in a moment."
    }

    /** Keep Editing on a "Not Posted" message. */
    fun clearError() { _error.value = null }

    /** On the screen if it is still open, otherwise as a banner over whatever is. */
    private fun reportSendError(message: String) {
        _error.value = message
        // The draft outlives a failed send, so leaving syncs it again.
        draftSessionClosed = false
        if (screenGone) notificationManager.showError(message)
    }

    /** The send is over; the GIF copies [onCleared] left for it go now. */
    private fun finishSend() {
        _isUploading.value = false
        _isPublishing.value = false
        if (screenGone) {
            uploadScope.cancel()
            deleteGifCopies(_attachments.value)
        }
    }

    /** How the attachments of one post ended up. */
    internal sealed class AttachmentUploadResult {
        /**
         * Every attachment is at least on this device. A null [QueuedMediaPost.Media.url]
         * means no outside server took it yet; [unreachableServers] is what was tried.
         */
        data class Done(
            val media: List<QueuedMediaPost.Media>,
            val unreachableServers: List<String>,
        ) : AttachmentUploadResult()

        /** The post cannot be sent or queued; [message] says why. */
        data class Failed(val message: String) : AttachmentUploadResult()
    }
}
