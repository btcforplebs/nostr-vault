package com.nostrvault.data.podcast

import android.content.Context
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.MuteList
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.decryptOwnList
import com.nostrvault.service.encryptOwnList
import com.nostrvault.service.isReadOnlyAccount
import com.nostrvault.service.publishMergedList
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.notification.PillTone
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The active account's podcast subscriptions (Audio plan B6): one NIP-51 kind
 * 10054. Private by default: the shows sit NIP-44-encrypted to the account's
 * own key in `content`, so only its devices can read them. "Share my shows"
 * (off by default, Logen 2026-12-01, call C) moves them into public `url` /
 * `p` tags other apps and B5's discovery read.
 *
 * Every write goes through [publishMergedList], built on the newest list the
 * account's relays agree on, so a show added on another device stays. A write
 * never goes out when the private part of that list can't be decrypted here:
 * it would replace shows it couldn't see. Apple twin: PodcastSubscriptionStore.swift.
 */
@Singleton
class PodcastSubscriptionStore @Inject constructor(
    @ApplicationContext private val context: Context,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val notifications: NotificationManager,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val prefs by lazy { context.getSharedPreferences("podcasts", Context.MODE_PRIVATE) }

    /** The opened list; empty until read. */
    private val _list = MutableStateFlow(PodcastSubscriptionList())
    val list: StateFlow<PodcastSubscriptionList> = _list.asStateFlow()
    /** "Share my shows" as it stands for the list held. */
    private val _isShared = MutableStateFlow(false)
    val isShared: StateFlow<Boolean> = _isShared.asStateFlow()
    private val _isSaving = MutableStateFlow(false)
    val isSaving: StateFlow<Boolean> = _isSaving.asStateFlow()
    /** The private part of the list held couldn't be opened here: says some shows are missing, and blocks writes. */
    private val _privatePartUnreadable = MutableStateFlow(false)
    val privatePartUnreadable: StateFlow<Boolean> = _privatePartUnreadable.asStateFlow()

    private var author = ""
    private var event: NostrEvent? = null
    private var loadedAt = 0L
    private val reading = Mutex()

    val canEdit: Boolean get() = !nostrService.isReadOnlyAccount() && !_privatePartUnreadable.value

    fun contains(item: PodcastSubscription): Boolean = _list.value.contains(item)

    // ---- Share choice when the list is empty

    private fun shareWhenEmpty(hex: String): Boolean = prefs.getBoolean("shareShows.$hex", false)

    // ---- Reading

    /** Reads the newest list when it's older than five minutes or the account changed ([force] always). */
    suspend fun refresh(force: Boolean = false) {
        val hex = nostrService.activeHexPubkey
        if (hex.isEmpty()) { reset(""); return }
        reading.withLock {
            if (!force && hex == author && System.currentTimeMillis() - loadedAt < FRESH_MS) return
            if (hex != author) reset(hex)
            read(hex)
        }
    }

    private fun reset(hex: String) {
        author = hex
        event = null
        _list.value = PodcastSubscriptionList()
        _privatePartUnreadable.value = false
        _isShared.value = if (hex.isEmpty()) false else shareWhenEmpty(hex)
    }

    private suspend fun read(hex: String) {
        val relays = (nostrService.ownListRelays(hex) + configStore.config.value.readRelays.take(3)).distinct()
        val newest = runCatching { nostrService.lookupNewestReplaceable(PodcastSubscriptionList.KIND, hex, relays).event }.getOrNull()
        if (author != hex) return
        loadedAt = System.currentTimeMillis()
        if (newest == null || !newest.pubkey.equals(hex, ignoreCase = true) || newest.kind != PodcastSubscriptionList.KIND) return
        val held = event
        if (held != null && (newest.createdAt < held.createdAt || newest.id == held.id)) return
        open(newest)
    }

    private suspend fun open(newest: NostrEvent) {
        val privateTags = privateTags(newest)
        if (!author.equals(newest.pubkey, ignoreCase = true)) return
        event = newest
        _privatePartUnreadable.value = privateTags == null
        val list = PodcastSubscriptionList.read(newest.tags, privateTags)
        _list.value = list
        _isShared.value = list.isShared(shareWhenEmpty(author))
    }

    /** The private part as tags: [] when there is none, null when it can't be decrypted or isn't a tag array. */
    private suspend fun privateTags(event: NostrEvent): List<List<String>>? {
        if (event.content.isEmpty()) return emptyList()
        val plain = runCatching {
            nostrService.decryptOwnList(event.pubkey.lowercase(), event.content, MuteList.isNip04(event.content))
        }.getOrNull() ?: return null
        return PodcastSubscriptionList.privateTags(plain)
    }

    // ---- Writing

    fun subscribe(item: PodcastSubscription) = apply(PodcastSubscriptionList.Change.Add(item))
    fun unsubscribe(item: PodcastSubscription) = apply(PodcastSubscriptionList.Change.Remove(item))

    fun setShared(on: Boolean) {
        val hex = nostrService.activeHexPubkey
        if (hex.isEmpty()) return
        prefs.edit().putBoolean("shareShows.$hex", on).apply()
        if (_list.value.isEmpty) { _isShared.value = on; return }
        apply(PodcastSubscriptionList.Change.Share(on))
    }

    private enum class Failure { UNREADABLE, ENCRYPT }

    private fun apply(change: PodcastSubscriptionList.Change) {
        if (nostrService.isReadOnlyAccount() || _isSaving.value) return
        val hex = nostrService.activeHexPubkey
        if (hex.isEmpty() || hex != author) return
        val shareWhenEmpty = shareWhenEmpty(hex)
        _isSaving.value = true
        var failure: Failure? = null
        var noChange = false
        fun done(message: (() -> Unit)? = null) = scope.launch {
            _isSaving.value = false
            message?.invoke()
        }
        nostrService.publishMergedList(
            kind = PodcastSubscriptionList.KIND,
            author = hex,
            forceOwner = false,
            onRefused = { why -> done { notifications.showError("Shows not saved: $why") } },
            onNotSigned = { done { notifications.showError("Shows not saved: your signer didn't answer") } },
            onUnchanged = {
                done {
                    when (failure) {
                        Failure.UNREADABLE -> notifications.showError("Shows not saved: your private list couldn't be opened on this device")
                        Failure.ENCRYPT -> notifications.showError("Shows not saved: couldn't encrypt your list")
                        null -> if (!noChange) notifications.showError("Shows not saved")
                    }
                }
            },
            onSigned = { published ->
                done {
                    if (!published.pubkey.equals(hex, ignoreCase = true) || author != hex) return@done
                    loadedAt = System.currentTimeMillis()
                    if (published.id != event?.id) scope.launch { open(published) }
                    toast(change)
                }
            },
        ) { base ->
            val tags = base?.tags.orEmpty()
            val content = base?.content.orEmpty()
            val basePrivate = if (base == null) emptyList() else privateTags(base)
            if (basePrivate == null) { failure = Failure.UNREADABLE; return@publishMergedList null }
            val edit = PodcastSubscriptionList.edit(tags, basePrivate, change, shareWhenEmpty)
            // Nothing to change (removing from no list, adding what's there): publish nothing.
            if (edit.keepContent && edit.list.publicTags == tags) { noChange = true; return@publishMergedList null }
            if (edit.keepContent) return@publishMergedList edit.list.publicTags to content
            val plain = edit.list.privatePlaintext ?: return@publishMergedList edit.list.publicTags to ""
            val sealed = runCatching { nostrService.encryptOwnList(hex, plain, false) }.getOrNull()
            // Only a ciphertext this device can open again goes out.
            if (sealed.isNullOrEmpty() || runCatching { nostrService.decryptOwnList(hex, sealed, false) }.getOrNull() != plain) {
                failure = Failure.ENCRYPT
                return@publishMergedList null
            }
            edit.list.publicTags to sealed
        }
    }

    private fun toast(change: PodcastSubscriptionList.Change) {
        val message = when (change) {
            is PodcastSubscriptionList.Change.Add -> "Subscribed"
            is PodcastSubscriptionList.Change.Remove -> "Unsubscribed"
            is PodcastSubscriptionList.Change.Share -> if (change.on) "Your shows are public" else "Your shows are private"
        }
        notifications.showToast(message, PillTone.SUCCESS)
    }

    companion object {
        private const val FRESH_MS = 5 * 60 * 1000L
    }
}
