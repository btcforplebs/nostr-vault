package com.nostrvault.service.audio

import android.content.Context
import com.nostrvault.data.podcast.PodcastFeedLoader
import com.nostrvault.data.podcast.PodcastNostrShowLoader
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.service.NostrService
import com.nostrvault.service.NWCService
import com.nostrvault.service.WalletStatus
import com.nostrvault.service.music.PlaybackObserver
import com.nostrvault.service.music.PlayerTrack
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Streaming sats while listening (F4 design §4c-§4f). Off by default. The player reports its position on every tick;
 * this counts content time on the media clock, owes each recipient its share ([ValueStreamLedger]) and settles in
 * batches through the linked NWC wallet ([ValueStreamPayer]). Settles happen when a recipient is owed enough, when
 * an episode ends, after 10 minutes paused and when the app leaves the foreground. Ledger and settings stay on this
 * device (the day cap is per device in v1). Runs on the main thread, as the player calls it.
 * Apple twin `Services/Audio/ValueStreamService.swift`.
 */
@Singleton
class ValueStreamService @Inject constructor(
    @ApplicationContext context: Context,
    private val nostrService: NostrService,
    private val feeds: PodcastFeedLoader,
    private val nostrShows: PodcastNostrShowLoader,
    private val nwcService: NWCService,
    private val walletStatus: WalletStatus,
) : PlaybackObserver {
    private val prefs = context.getSharedPreferences("nv_value_stream", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val _settings = MutableStateFlow(read(SETTINGS_KEY) ?: ValueStreamLedger.Settings())
    val settings: StateFlow<ValueStreamLedger.Settings> = _settings.asStateFlow()
    private val _ledger = MutableStateFlow(
        (read<ValueStreamLedger>(LEDGER_KEY) ?: ValueStreamLedger()).dropOld(now()).first,
    )
    val ledger: StateFlow<ValueStreamLedger> = _ledger.asStateFlow()

    /** Per-episode off switch from the ⚡ pill (S2). */
    private val _pausedEpisodes = MutableStateFlow<Set<String>>(emptySet())
    val pausedEpisodes: StateFlow<Set<String>> = _pausedEpisodes.asStateFlow()

    /** Why streaming isn't running for what's playing, for the pill. */
    private val _note = MutableStateFlow<String?>(null)
    val note: StateFlow<String?> = _note.asStateFlow()

    private data class Playing(
        val id: String,
        val show: String,
        val title: String,
        val recipients: List<ValueStreamLedger.Recipient>,
        val lastElapsed: Double,
        val lastWallMs: Long,
    )

    private var playing: Playing? = null
    private var settling = false
    private var askedAtMs = 0L
    private var pausedAtMs: Long? = null

    fun update(settings: ValueStreamLedger.Settings) {
        _settings.value = settings
        save()
    }

    fun setEpisodePaused(id: String, paused: Boolean) {
        _pausedEpisodes.value = if (paused) _pausedEpisodes.value + id else _pausedEpisodes.value - id
    }

    /** Sats paid today, fees included. */
    fun paidToday(): Long = _ledger.value.paidPerDay[ValueStreamLedger.day(now())] ?: 0

    // ── From the player ──

    override fun observe(track: PlayerTrack, elapsedSec: Double, rate: Double, playing: Boolean) {
        val settings = _settings.value
        if (!settings.enabled || (track.podcast == null && songAuthor(track) == null)) return
        if (this.playing?.id != track.id) start(track, elapsedSec)
        val p = this.playing ?: return
        val nowMs = System.currentTimeMillis()
        val seconds = ValueStreamLedger.contentSeconds(p.lastElapsed, elapsedSec, (nowMs - p.lastWallMs) / 1000.0, rate, playing)
        this.playing = p.copy(lastElapsed = elapsedSec, lastWallMs = nowMs)
        if (playing) pausedAtMs = null else if (pausedAtMs == null) pausedAtMs = nowMs
        if (p.id in _pausedEpisodes.value || p.recipients.isEmpty()) return
        val (next, ok) = _ledger.value.accrue(seconds, settings, p.recipients, p.id, ValueStreamLedger.day(now()), now())
        _ledger.value = next
        _note.value = if (ok) ValueRecipients.skippedLine(p.recipients) else "Cap reached: streaming stopped."
        val pausedLong = pausedAtMs?.let { nowMs - it >= PAUSE_FLUSH_MS } == true
        settle(flush = pausedLong)
    }

    override fun ended(track: PlayerTrack) {
        if (playing?.id == track.id) settle(flush = true)
    }

    override fun leftForeground() = settle(flush = true)

    private fun start(track: PlayerTrack, elapsedSec: Double) {
        if (playing != null) settle(flush = true)
        val (show, recipients) = recipients(track)
        playing = Playing(track.id, show, track.title, recipients, elapsedSec, System.currentTimeMillis())
        _note.value = if (recipients.isEmpty()) "No one here takes sats yet." else ValueRecipients.skippedLine(recipients)
    }

    // ── Who ──

    /** An RSS show's value block; a Nostr show's verified hosts' own `lud16` (never the show key's, Tron M1); a song's author. */
    fun recipients(track: PlayerTrack): Pair<String, List<ValueStreamLedger.Recipient>> {
        val profiles = nostrService.profiles.value
        track.podcast?.let { podcast ->
            return when (val show = podcast.show) {
                is PodcastShowRef.Feed -> {
                    val feed = feeds.feed(show.url)
                    (feed?.title ?: track.artist) to ValueRecipients.forFeed(feed?.valueRecipients.orEmpty())
                }
                is PodcastShowRef.Nostr -> {
                    val s = nostrShows.show(show.pubkey)
                    val hosts = s?.hosts.orEmpty()
                    val lud16 = hosts.mapNotNull { h -> profiles[h]?.lud16?.let { h to it } }.toMap()
                    (s?.title ?: track.artist) to ValueRecipients.forNostrShow(show.pubkey, hosts, lud16)
                }
            }
        }
        songAuthor(track)?.let { author ->
            return track.artist to ValueRecipients.forSong(profiles[author]?.lud16, author)
        }
        return track.artist to emptyList()
    }

    // ── Settle ──

    private fun settle(flush: Boolean) {
        val p = playing
        if (settling || p == null) { save(); return }
        val due = _ledger.value.due(flush, emptyMap())
        // Nothing is being settled now, so whatever is in flight never got its answer (the app stopped, or the wallet
        // wasn't sure).
        val unanswered = if (System.currentTimeMillis() - askedAtMs >= ASK_EVERY_MS) _ledger.value.inFlight else emptyList()
        if (due.isEmpty() && unanswered.isEmpty()) { save(); return }
        settling = true
        val pay: (suspend (String) -> Unit)? =
            if (walletStatus.current().hasWallet) { bolt11 -> nwcService.payInvoice(bolt11, personAsked = false) } else null
        val day = ValueStreamLedger.day(now())
        // In flight before paying: a settle is never paid twice.
        val out = ValueStreamLedger.Sent(episode = p.id, day = day, at = now())
        _ledger.value = due.fold(_ledger.value) { l, d -> l.markInFlight(d.address, d.msat, out) }
        save()
        scope.launch {
            try {
                for (d in due) {
                    val outcome = withContext(Dispatchers.IO) {
                        ValueStreamPayer.settle(d.address, d.msat, p.show, p.title, willPay = { willPay(d.address, it) }, pay = pay)
                    }
                    _ledger.value = when (outcome) {
                        is ValueStreamPayer.Outcome.Paid -> _ledger.value.settled(d.address, d.msat, outcome.feeSat, p.id, day)
                        is ValueStreamPayer.Outcome.NotNow -> _ledger.value.failed(d.address, d.msat)
                        ValueStreamPayer.Outcome.MayStillSettle -> _ledger.value
                    }
                    save()
                }
                if (unanswered.isNotEmpty()) ask(unanswered)
            } finally {
                settling = false
            }
        }
    }

    /** On disk before the wallet is asked, or a stopped app would think this was never paid and pay it again. */
    private suspend fun willPay(address: String, paymentHash: String): Boolean = withContext(Dispatchers.Main.immediate) {
        _ledger.value = _ledger.value.paying(address, paymentHash)
        edit().commit()
    }

    /** How the settles to [addresses] ended, from the wallet's history. */
    private suspend fun ask(addresses: List<String>) {
        askedAtMs = System.currentTimeMillis()
        val sent = addresses.mapNotNull { _ledger.value.sent[it] }.filter { it.paymentHash != null }
        val history = withContext(Dispatchers.IO) {
            ValueStreamPayer.inHistory(sent.mapNotNull { it.paymentHash }.toSet(), sent.minOfOrNull { it.at } ?: 0) { offset ->
                nwcService.listTransactions(offset = offset)
            }
        }
        for (address in addresses) {
            val out = _ledger.value.sent[address]
            val rows = out?.paymentHash?.let(history::get).orEmpty()
            _ledger.value = _ledger.value.ended(address, ValueStreamLedger.answer(out, rows, now()), rows.maxOfOrNull { it.feeSats } ?: 0)
        }
        save()
    }

    private fun save() = edit().apply()

    private fun edit() = prefs.edit()
        .putString(SETTINGS_KEY, json.encodeToString(ValueStreamLedger.Settings.serializer(), _settings.value))
        .putString(LEDGER_KEY, json.encodeToString(ValueStreamLedger.serializer(), _ledger.value))

    private inline fun <reified T> read(key: String): T? =
        prefs.getString(key, null)?.let { runCatching { json.decodeFromString<T>(it) }.getOrNull() }

    companion object {
        private const val SETTINGS_KEY = "settings"
        private const val LEDGER_KEY = "ledger"
        /** How often the wallet's history is asked about settles with no answer: a phone wallet is woken for it. */
        private const val ASK_EVERY_MS = 5 * 60 * 1000L
        private const val PAUSE_FLUSH_MS = 10 * 60 * 1000L

        fun now(): Long = System.currentTimeMillis() / 1000

        /** A Nostr song's author: the pubkey in its `36787:<pubkey>:<d>` address. */
        fun songAuthor(track: PlayerTrack): String? {
            val address = (track.source as? AudioSource.NostrTrack)?.address ?: return null
            val parts = address.split(":")
            return if (parts.size >= 2) parts[1].lowercase() else null
        }
    }
}
