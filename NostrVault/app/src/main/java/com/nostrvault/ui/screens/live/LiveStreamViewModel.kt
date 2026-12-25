package com.nostrvault.ui.screens.live

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.LiveStream
import com.nostrvault.service.FeedService
import com.nostrvault.service.threadTrustGateSet
import com.nostrvault.service.threadTrustSet
import com.nostrvault.service.LiveChatService
import com.nostrvault.service.LiveFeedService
import com.nostrvault.service.NostrService
import com.nostrvault.service.ZapSendService
import com.nostrvault.ui.screens.BlossomMediaItem
import com.nostrvault.ui.screens.BlossomPickerMedia
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * Chat and zaps for the stream on screen.
 *
 * Joining connects to the streaming relays for as long as this screen is up;
 * leaving disconnects. A live room's traffic is not something to keep a socket
 * open for behind a screen nobody is watching.
 */
@HiltViewModel
class LiveStreamViewModel @Inject constructor(
    private val liveChatService: LiveChatService,
    private val zapSendService: ZapSendService,
    private val nostrService: NostrService,
    private val feedService: FeedService,
    private val blossomPickerMedia: BlossomPickerMedia,
    private val liveFeedService: LiveFeedService,
    private val configStore: ConfigStore,
    private val chatMediaUpload: LiveChatMediaUpload,
) : ViewModel() {

    /** Who this account follows, for the host's Follow button. */
    val followed: StateFlow<List<String>> = feedService.followedPubkeys

    /** Follows the host, or unfollows them if followed. A failure shows in the status line. */
    fun toggleFollow(pubkey: String) {
        val following = feedService.isFollowing(pubkey)
        val result = if (following) feedService.unfollowUser(pubkey) else feedService.followUser(pubkey)
        result.exceptionOrNull()?.let { _status.value = followFailure(it) }
    }

    private fun followFailure(e: Throwable): String = when (e) {
        is com.nostrvault.service.FollowActionError.ReadOnly ->
            "This account can't sign. Add its key in Settings to follow."
        is com.nostrvault.service.FollowActionError.ContactsNotLoaded,
        is com.nostrvault.service.ContactManager.FollowActionError.ListUnavailable ->
            "Your follow list hasn't loaded yet. Try again in a moment."
        else -> e.message ?: "Couldn't change the follow"
    }

    /** Mutes a chatter: the app's block, which hides them everywhere, chat included. */
    fun muteChatter(pubkey: String) {
        viewModelScope.launch { feedService.blockUser(pubkey) }
    }

    /** The active account's muted people, so their chat lines disappear as they are muted. */
    /**
     * Who passes [com.nostrvault.data.model.TrustGate] in chat: your web,
     * whatever Global's Everyone shield says (Logen 2026-12-04, iOS
     * `LiveChatService` on `feedGate`). Empty = web not loaded.
     */
    val trusted: StateFlow<Set<String>?> = feedService.threadTrustGateSet
        .stateIn(viewModelScope, SharingStarted.Eagerly, feedService.threadTrustSet())

    val myPubkey: String get() = nostrService.activeHexPubkey

    val blocked: StateFlow<Set<String>> = configStore.config
        .map { feedService.blockedHexForActiveAccount() }
        .stateIn(viewModelScope, SharingStarted.Eagerly, feedService.blockedHexForActiveAccount())

    /** The GIF picker's "Save to my Blossom", shared with the composer. */
    val saveGifsToBlossom: StateFlow<Boolean> = configStore.config
        .map { it.saveGifsToBlossom }
        .stateIn(viewModelScope, SharingStarted.Eagerly, configStore.config.value.saveGifsToBlossom)

    fun setSaveGifsToBlossom(on: Boolean) = configStore.update { it.copy(saveGifsToBlossom = on) }

    fun showStatus(message: String?) { _status.value = message }

    private val _uploading = MutableStateFlow(false)
    val uploading: StateFlow<Boolean> = _uploading.asStateFlow()

    /** Puts a photo, video or GIF on the user's media servers; [onLink] gets its URL. */
    fun uploadChatMedia(
        uri: android.net.Uri,
        onLink: (String) -> Unit,
        mimeType: String? = null,
        /** A temporary copy the app made (a downloaded GIF), deleted once it is up or has failed. */
        deleteAfter: java.io.File? = null,
    ) {
        if (_uploading.value) { deleteAfter?.delete(); return }
        viewModelScope.launch {
            _uploading.value = true
            _status.value = "Uploading…"
            val result = try { chatMediaUpload.upload(uri, mimeType) } finally { deleteAfter?.delete() }
            when (val out = result) {
                is LiveChatMediaUpload.Outcome.Hosted -> { _status.value = null; onLink(out.url) }
                is LiveChatMediaUpload.Outcome.Failed -> _status.value = out.message
            }
            _uploading.value = false
        }
    }

    /** Wallet settings' default zap, in sats: where the zap sheet starts. */
    fun defaultZapAmount(): Int = configStore.config.value.defaultZapAmount

    val messages: StateFlow<List<LiveChatService.ChatEntry>> = liveChatService.messages

    /** The stream's emoji reactions as they arrive (kind 7, LiveReactions); the screen bursts them. */
    val reactions = liveChatService.reactions

    /** Sends [emoji] as a kind 7 on the stream; [onSigned] gets its id at once, to show it before the relays echo it. */
    fun react(stream: LiveStream, emoji: String, onSigned: (String) -> Unit) {
        viewModelScope.launch {
            val id = liveChatService.react(stream, emoji)
            if (id != null) onSigned(id) else _status.value = "Could not send the reaction"
        }
    }

    /** Media for the chat's Blossom picker, the same list the composer shows. */
    suspend fun loadBlossomMedia(): List<BlossomMediaItem> = blossomPickerMedia.load()
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    private val _status = MutableStateFlow<String?>(null)
    val status: StateFlow<String?> = _status.asStateFlow()

    private val _sending = MutableStateFlow(false)
    val sending: StateFlow<Boolean> = _sending.asStateFlow()

    fun join(stream: LiveStream) {
        // One view model serves every stream opened (LiveStreamHost sits
        // outside the nav graph), so the last stream's "Zapped" must not carry over.
        _status.value = null
        liveChatService.join(stream)
    }

    fun leave() = liveChatService.leave()

    /** Off screen the chat's sockets close; back on screen it picks up what it missed. */
    fun parkChat() = liveChatService.park()
    fun resumeChat() = liveChatService.resume()

    /** A chat line that didn't go out, for the box to take back: its stream, and the account that wrote it. */
    data class Unsent(val stream: String, val account: String, val text: String)

    private val _unsent = MutableStateFlow<Unsent?>(null)
    val unsent: StateFlow<Unsent?> = _unsent.asStateFlow()

    /** The words that didn't go out on [stream], once; null when there are none or another account wrote them. */
    fun takeUnsent(stream: LiveStream): String? {
        val held = _unsent.value?.takeIf { it.stream == stream.address } ?: return null
        _unsent.value = null
        return held.text.takeIf { held.account == nostrService.activeHexPubkey }
    }

    fun send(stream: LiveStream, text: String) {
        val account = nostrService.activeHexPubkey
        viewModelScope.launch {
            _sending.value = true
            val problem = liveChatService.send(stream, text)
            _sending.value = false
            if (problem != null) {
                _unsent.value = Unsent(stream.address, account, text)
                _status.value = problem
            }
        }
    }

    /**
     * Zap the stream's host. The stream address goes on the zap request so the
     * receipt lands in this room's chat rather than only in the host's notes.
     */
    fun zap(stream: LiveStream, sats: Int, comment: String = "") {
        viewModelScope.launch {
            _status.value = "Zapping $sats sats…"
            val result = zapSendService.zapNote(
                noteId = "",
                notePubkey = stream.hostPubkey,
                amountSats = sats,
                message = comment,
                addressTag = stream.address,
            )
            _status.value = result.fold(
                onSuccess = { "Zapped $sats sats" },
                onFailure = { it.message ?: "Zap failed" },
            )
        }
    }

    fun clearStatus() { _status.value = null }

    /**
     * NIP-56 report of the stream's host (the stream event has no id to hand),
     * then a block, as reporting does everywhere else in the app.
     */
    fun reportHost(stream: LiveStream, reason: String, description: String) {
        viewModelScope.launch {
            nostrService.reportUser(stream.hostPubkey, reason, description.ifBlank { null })
            feedService.blockUser(stream.hostPubkey)
            liveFeedService.removeStreams(byHost = stream.hostPubkey)
        }
    }

    fun blockHost(stream: LiveStream) {
        viewModelScope.launch {
            feedService.blockUser(stream.hostPubkey)
            liveFeedService.removeStreams(byHost = stream.hostPubkey)
        }
    }

    /**
     * Reports the event that carries the text — the receipt, for a zap line,
     * which is attributed to the payer — and blocks its author.
     */
    fun reportMessage(entry: LiveChatService.ChatEntry, reason: String, description: String) {
        viewModelScope.launch {
            nostrService.reportEvent(entry.id, entry.pubkey, reason, description.ifBlank { null })
            feedService.blockUser(entry.pubkey)
        }
    }
}
