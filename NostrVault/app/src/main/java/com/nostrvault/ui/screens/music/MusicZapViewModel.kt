package com.nostrvault.ui.screens.music

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.NostrService
import com.nostrvault.service.ZapSendService
import com.nostrvault.ui.notification.NotificationManager
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * Zap the artist from the now-playing tray: the same zap as a profile's Zap pill, to the person, not
 * a note (no `e` tag, NIP-57). iOS: ArtistZapPill (NowPlayingView.swift, #1084).
 */
@HiltViewModel
class MusicZapViewModel @Inject constructor(
    private val nostrService: NostrService,
    private val zapSendService: ZapSendService,
    private val notificationManager: NotificationManager,
    private val configStore: ConfigStore,
) : ViewModel() {
    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles
    val defaultZapSats: Int get() = configStore.config.value.defaultZapAmount.coerceAtLeast(1)

    fun hex(npub: String): String? = nostrService.npubToHex(npub)

    /** So the pill can tell whether the artist takes zaps (a lightning address on their profile). */
    fun loadProfile(hex: String) = nostrService.fetchMissingProfiles(listOf(hex))

    /**
     * Looks up the profiles of a song's split recipients; one still unknown after the usual lookup is read from the
     * relay its `zap` tag names (signature checked), so its lightning address is known (NIP-57 Appendix G).
     */
    fun loadSplitProfiles(splits: List<com.nostrvault.data.audio.ZapSplit>) {
        if (splits.isEmpty()) return
        nostrService.fetchMissingProfiles(splits.map { it.pubkey })
        viewModelScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            kotlinx.coroutines.delay(HINT_WAIT_MS)
            for (s in splits) {
                val relay = s.relay ?: continue
                if (profiles.value[s.pubkey] != null) continue
                val filter = """{"kinds":[0],"authors":["${s.pubkey}"],"limit":1}"""
                val ev = nostrService.queryRawEvents(listOf(filter), listOf(relay), timeoutMs = 6_000L)
                    .filter { (it["pubkey"] as? kotlinx.serialization.json.JsonPrimitive)?.content == s.pubkey }
                    .maxByOrNull { (it["created_at"] as? kotlinx.serialization.json.JsonPrimitive)?.content?.toLongOrNull() ?: 0L }
                    ?: continue
                if (!com.nostrvault.relay.HavenBridge.verifyEvent(ev.toString())) continue
                val content = (ev["content"] as? kotlinx.serialization.json.JsonPrimitive)?.content ?: continue
                val profile = com.nostrvault.data.local.ProfileRepository.parseMetadataContent(content, s.pubkey, null)?.first ?: continue
                if (profiles.value[s.pubkey] == null) nostrService.showLocalProfile(s.pubkey, profile)
            }
        }
    }

    /** Pays each split recipient their part of the zap, naming the song ([item]) on every zap. No 0-sat zaps. */
    fun zapSplit(shares: List<com.nostrvault.data.audio.ZapSplits.Share>, item: com.nostrvault.data.audio.AudioZapItem?) {
        shares.filter { it.sats > 0 }.forEach { zap(it.pubkey, it.sats, item) }
    }

    /** Pays [hex]; [item] names the song or podcast item it is for (Audio plan B8). */
    fun zap(hex: String, amount: Int = defaultZapSats, item: com.nostrvault.data.audio.AudioZapItem? = null) {
        viewModelScope.launch {
            // The zap pill reports the result (docs/pills.md).
            notificationManager.zapping(com.nostrvault.ui.screens.feed.zapRecipientName(profiles.value, hex), amount) {
                zapSendService.zapNote(noteId = item?.commentId ?: "", notePubkey = hex, amountSats = amount, item = item)
            }
        }
    }

    private companion object {
        /** How long the usual profile lookup gets before a split recipient's own relay is asked. */
        const val HINT_WAIT_MS = 4_000L
    }
}

/** Whether [profile] can be zapped: a lightning address (lud16) or LNURL (lud06). iOS: ArtistZapPill.lightningAddress. */
internal fun takesZaps(profile: FeedProfile?): Boolean =
    !profile?.lud16.isNullOrBlank() || !profile?.lud06.isNullOrBlank()
