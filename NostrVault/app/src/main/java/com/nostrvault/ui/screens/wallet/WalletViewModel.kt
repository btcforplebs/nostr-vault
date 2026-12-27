package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import com.nostrvault.service.LNURLPayResponse
import com.nostrvault.service.LNURLService
import com.nostrvault.service.LNURLWithdrawResponse
import com.nostrvault.service.NWCService
import com.nostrvault.service.NWCWalletChangedException
import com.nostrvault.service.NWCWalletException
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.MinibitsNwc
import com.nostrvault.service.WalletApp
import com.nostrvault.service.WalletAppText
import com.nostrvault.service.NwcBalanceCache
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import com.nostrvault.service.NostrService
import com.nostrvault.service.NwcBackupService
import com.nostrvault.service.PayingWallet
import com.nostrvault.data.model.NwcBackup
import com.nostrvault.service.ZapHistoryService
import com.nostrvault.service.WalletPayments
import com.nostrvault.service.WalletState
import com.nostrvault.service.WalletStatus
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.util.ZapDetail
import kotlinx.coroutines.CancellationException
import com.nostrvault.ui.screens.wallet.WalletLightningTab
import com.nostrvault.ui.screens.settings.InfoButton
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.theme.*
import com.nostrvault.util.Bolt11
import com.nostrvault.util.Bolt11Amount
import com.nostrvault.util.WalletTransaction
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import javax.inject.Inject

/**
 * The one Wallet screen (wallet plan §2): the NWC wallet with its send /
 * receive / history page, and the Zaps card.
 */
@HiltViewModel
class WalletViewModel @Inject constructor(
    private val configStore: ConfigStore,
    private val nwcService: NWCService,
    private val nostrService: NostrService,
    private val zapHistoryService: ZapHistoryService,
    private val nwcBackupService: NwcBackupService,
    private val walletStatus: WalletStatus,
    private val payments: WalletPayments,
) : ViewModel() {
    val config: StateFlow<HavenConfig> = configStore.config
    val walletState: StateFlow<WalletState> = walletStatus.state

    /** The pasted NWC link being tested before it is kept. */
    private val _connecting = MutableStateFlow(false)
    val connecting = _connecting.asStateFlow()

    /** The app whose link is being tested ("Checking Zeus…", "Waking up Minibits…"). */
    private val _connectingApp = MutableStateFlow(WalletApp.OTHER)
    val connectingApp = _connectingApp.asStateFlow()

    private val _connectError = MutableStateFlow<String?>(null)
    val connectError = _connectError.asStateFlow()

    /** Whose tutorials the wallet's cards count against. */
    val activeHexPubkey: String get() = nostrService.activeHexPubkey
    private val _lightningBalance = MutableStateFlow(NwcBalanceCache.forLink(configStore.config.value.nwcURI)?.sats)
    val lightningBalance = _lightningBalance.asStateFlow()

    /** When the balance on screen was read; it stays when a sleeping wallet doesn't answer. */
    private val _balanceAt = MutableStateFlow(NwcBalanceCache.forLink(configStore.config.value.nwcURI)?.atMillis)
    val balanceAt = _balanceAt.asStateFlow()

    /** Why the last balance read failed ("Open Zeus, then pull to refresh"); null once one lands. */
    private val _balanceError = MutableStateFlow<String?>(null)
    val balanceError = _balanceError.asStateFlow()

    /** A pull to refresh is running (balance, then history). */
    private val _refreshing = MutableStateFlow(false)
    val refreshing = _refreshing.asStateFlow()

    /** The balance read in flight; history waits for it, so a sleeping wallet is woken once. */
    private var balanceJob: Job? = null

    /** The last balance read got no answer: history then doesn't wait another 35 s for the same sleeping wallet. */
    private var balanceTimedOut = false

    // Shared operation state
    private val _busy = MutableStateFlow(false)
    val busy: StateFlow<Boolean> = combine(_busy, payments.paying) { here, paying -> here || paying }
        .stateIn(viewModelScope, SharingStarted.Eagerly, payments.paying.value)

    private val _error = MutableStateFlow<String?>(null)
    val error = _error.asStateFlow()

    private val _message = MutableStateFlow<String?>(null)
    val message = _message.asStateFlow()

    // Lightning receive
    private val _generatedInvoice = MutableStateFlow<String?>(null)
    val generatedInvoice = _generatedInvoice.asStateFlow()

    // Lightning history (NIP-47 list_transactions)
    private val _transactions = MutableStateFlow<List<WalletTransaction>>(emptyList())
    val transactions = _transactions.asStateFlow()

    private val _historyLoading = MutableStateFlow(false)
    val historyLoading = _historyLoading.asStateFlow()

    private val _historyError = MutableStateFlow<String?>(null)
    val historyError = _historyError.asStateFlow()

    /** [historyError] is about "Show more", so it belongs at the end of the list. */
    private val _historyErrorAtEnd = MutableStateFlow(false)
    val historyErrorAtEnd = _historyErrorAtEnd.asStateFlow()

    /** The wallet, or this connection's permissions, does not share history. */
    private val _historyUnsupported = MutableStateFlow(false)
    val historyUnsupported = _historyUnsupported.asStateFlow()

    private val _canLoadMoreHistory = MutableStateFlow(false)
    val canLoadMoreHistory = _canLoadMoreHistory.asStateFlow()

    /** Who each zap in the history came from, keyed by transaction id. */
    private val _zapDetails = MutableStateFlow<Map<String, ZapDetail>>(emptyMap())
    val zapDetails = _zapDetails.asStateFlow()

    /** The zapped posts, keyed by post id. */
    private val _zapPosts = MutableStateFlow<Map<String, FeedNote>>(emptyMap())
    val zapPosts = _zapPosts.asStateFlow()

    val profiles: StateFlow<Map<String, FeedProfile>> = nostrService.profiles

    val myPubkey: String get() = nostrService.activeHexPubkey

    /** A refresh asked for while a page was loading; it runs once that page lands. */
    private var historyRefreshPending = false

    // Wallet slot on this Nostr account (NIP-78, Wisp's format), and whose
    // account it was read for: an action on another account's state would
    // publish into the wrong slot.
    private val _backupStatus = MutableStateFlow<NwcBackup.Status>(NwcBackup.Status.Unknown)
    val backupStatus = _backupStatus.asStateFlow()
    private var backupStatusAccount = ""

    private val _backupChecked = MutableStateFlow(false)
    val backupChecked = _backupChecked.asStateFlow()

    private val _backupBusy = MutableStateFlow(false)
    val backupBusy = _backupBusy.asStateFlow()

    private val _backupError = MutableStateFlow<String?>(null)
    val backupError = _backupError.asStateFlow()

    init {
        walletStatus.refresh()
        refreshBalance()
        // Re-read on every account switch, as iOS keys on the active pubkey.
        viewModelScope.launch {
            configStore.config.map { it.activeOrOwnerNpub() }.distinctUntilChanged().collect {
                refreshBackupStatus(askSigner = false)
            }
        }
        // The Wallet page stays open under the wallet's own page, and each has a view model:
        // what one reads or saves shows on both.
        viewModelScope.launch {
            NwcBalanceCache.last.collect { read ->
                if (read == null || read.uri != config.value.nwcURI) return@collect
                _lightningBalance.value = read.sats
                _balanceAt.value = read.atMillis
                _balanceError.value = null
            }
        }
        viewModelScope.launch {
            nwcBackupService.written.collect { now ->
                if (now == null || now.account != nostrService.activeHexPubkey) return@collect
                backupStatusAccount = now.account
                _backupStatus.value = now.status
                _backupChecked.value = true
            }
        }
    }

    /** Reads the slot again; [askSigner] lets the signer decrypt (the user tapped). */
    fun refreshBackupStatus(askSigner: Boolean) {
        val account = nostrService.activeHexPubkey
        if (account != backupStatusAccount) {
            _backupStatus.value = NwcBackup.Status.Unknown
            _backupChecked.value = false
        }
        backupStatusAccount = account
        viewModelScope.launch {
            if (askSigner) _backupBusy.value = true
            val before = nwcBackupService.written.value
            val status = nwcBackupService.status(account, askSigner)
            // A switch while the lookup ran: that answer belongs to someone else.
            // A save or a removal while it ran: that answer is from before it.
            if (nostrService.activeHexPubkey == account && nwcBackupService.written.value === before) {
                _backupStatus.value = status
                _backupChecked.value = true
            }
            if (askSigner) _backupBusy.value = false
        }
    }

    /** Puts the wallet saved on this account into use. It was tested when it was saved. */
    fun useSavedWallet() {
        val saved = _backupStatus.value as? NwcBackup.Status.Saved ?: return
        // The backup has no app tag: Minibits is still told by its relay, anything else is "your wallet".
        keepNwcLink(saved.uri, WalletApp.of(saved.uri, null))
    }

    /**
     * The "Save wallet to my Nostr account" switch (on saves the wallet in use)
     * and "Remove from my account" (off). Locked to the account the screen
     * shows, all the way to publishing.
     */
    fun setSaveToAccount(on: Boolean) {
        if (_backupBusy.value) return
        val lock = nostrService.lockPostingAccount()
        if (lock.hex != backupStatusAccount) {
            _backupError.value = "The account changed. Nothing was published; check again."
            refreshBackupStatus(askSigner = false)
            return
        }
        val uri = config.value.nwcURI.orEmpty()
        viewModelScope.launch {
            _backupBusy.value = true
            _backupError.value = null
            val problem = if (on) nwcBackupService.save(uri, lock) else nwcBackupService.clear(lock)
            // Done: the new state comes through nwcBackupService.written, to the account it was done for.
            if (problem != null) _backupError.value = problem
            _backupBusy.value = false
        }
    }

    // ── Connecting and disconnecting the NWC wallet ──────────────

    /**
     * Connect: the link is kept only once the wallet answered get_balance
     * (with a balance, or with an error such as RESTRICTED from a pay-only
     * link), so a typo or a dead relay never gets saved (the old field saved every
     * keystroke). The test waits [MinibitsNwc.CONNECT_TEST_MS] for a phone
     * wallet's push wake; a link that still doesn't answer is not kept (Logen
     * 2026-12-11). [fromApp] is the app whose paste button was used (Zeus),
     * saved with the link for the copy; otherwise Minibits is still told by
     * its relay. [onConnected] clears the field.
     */
    fun connectNwc(input: String, fromApp: WalletApp? = null, onConnected: () -> Unit = {}) {
        val uri = input.trim()
        if (_connecting.value) return
        _connectError.value = null
        if (nwcService.parseURI(uri) == null || !uri.startsWith("nostr+walletconnect:")) {
            _connectError.value = "That isn't a Nostr Wallet Connect link. It starts with nostr+walletconnect://"
            return
        }
        // A shared link replacing a linked wallet: the connect box isn't on
        // screen, so progress and errors go to the lane instead.
        val replacing = walletStatus.current().hasNWC
        if (replacing) _message.value = "Testing the shared wallet link… This can take up to 45 seconds."
        val app = fromApp ?: WalletApp.of(uri, null)
        _connectingApp.value = app
        viewModelScope.launch {
            _connecting.value = true
            try {
                val msat = nwcService.getBalance(uri, MinibitsNwc.CONNECT_TEST_MS)
                keepNwcLink(uri, app, testedSats = msat / 1000)
                _message.value = "Connected · Spendable ${"%,d".format(msat / 1000)} sats"
                onConnected()
            } catch (e: CancellationException) {
                throw e
            } catch (e: NWCWalletException) {
                if (WalletAppText.isExpired(app, e)) {
                    // Z1: a Zeus link that can't read the balance has expired or was deleted.
                    _connectError.value = WalletAppText.ZEUS_EXPIRED
                    return@launch
                }
                // The wallet answered, so the link works; it just won't share
                // the balance (a pay-only link from a budget app). Keep it.
                keepNwcLink(uri, app)
                _lightningBalance.value = null
                _message.value = "Connected"
                onConnected()
            } catch (e: NWCTimeoutException) {
                _connectError.value = WalletAppText.connectTimeout(app)
            } catch (e: Exception) {
                _connectError.value = "Your wallet didn't answer, so the link wasn't saved. " +
                    "Check it's switched on and try again. (${e.message ?: "no reply"})"
            } finally {
                _connecting.value = false
                if (replacing) _connectError.value?.let { _error.value = it; _connectError.value = null }
            }
        }
    }

    /** The field changed: an old "didn't answer" no longer describes it. */
    fun clearConnectError() { _connectError.value = null }

    /** "Paste link from Zeus": paste what was copied and test it at once; the link is kept as Zeus'. */
    fun pasteAndConnect(clip: String?, onConnected: () -> Unit = {}) {
        if (!MinibitsNwc.isNwcLink(clip)) {
            _connectError.value = WalletAppText.NOTHING_TO_PASTE
            return
        }
        connectNwc(clip!!, WalletApp.ZEUS, onConnected)
    }

    /**
     * Saves the link; the first wallet turns zap buttons on once. [testedSats]
     * is the balance the connect test just read, so it isn't asked twice
     * (a sleeping wallet would be woken again).
     */
    private fun keepNwcLink(uri: String, app: WalletApp, testedSats: Long? = null) {
        val first = !walletStatus.current().hasWallet
        configStore.update { c -> c.copy(nwcURI = uri, nwcWalletApp = app.tag).let { if (first) it.withWalletConnected() else it } }
        walletStatus.refresh()
        _balanceError.value = null
        if (testedSats != null) {
            NwcBalanceCache.put(uri, testedSats)
            _lightningBalance.value = testedSats
            _balanceAt.value = NwcBalanceCache.forLink(uri)?.atMillis
        } else {
            _lightningBalance.value = null
            _balanceAt.value = null
            refreshBalance()
        }
    }

    /** The app the linked wallet's link came from. */
    private fun linkedApp(): WalletApp = config.value.let { WalletApp.of(it.nwcURI, it.nwcWalletApp) }

    /** Where the linked wallet talks: its relay's host, for the card's title line. */
    fun nwcRelayHost(): String? = config.value.nwcURI?.let(nwcService::parseURI)?.relayURL
        ?.let { runCatching { java.net.URI(it).host }.getOrNull() ?: it }

    /** Disconnect: forgets the link on this device. A copy saved on the account stays. */
    fun disconnectNwc() {
        configStore.update { it.copy(nwcURI = null, nwcWalletApp = null) }
        NwcBalanceCache.clear()
        _lightningBalance.value = null
        _balanceAt.value = null
        _balanceError.value = null
        _transactions.value = emptyList()
        walletStatus.refresh()
    }

    // ── Zaps card ─────────────────────────────────────────────────
    fun setZapButtons(on: Boolean) = configStore.update { it.withZapButtons(on) }
    fun setDefaultZap(sats: Int) = configStore.update { it.copy(defaultZapAmount = sats.coerceAtLeast(1)) }

    /**
     * Reads the balance. A wallet that doesn't answer (Minibits asleep) keeps
     * the last balance on screen with its age, and says what to do.
     */
    fun refreshBalance() {
        if (balanceJob?.isActive == true) return
        balanceJob = viewModelScope.launch {
            // NWC get_balance returns millisats (NIP-47); display as sats like iOS.
            val uri = config.value.nwcURI
            if (uri.isNullOrBlank()) { _lightningBalance.value = null; return@launch }
            try {
                val sats = nwcService.getBalance() / 1000
                if (config.value.nwcURI != uri) return@launch
                NwcBalanceCache.put(uri, sats)
                _lightningBalance.value = sats
                _balanceAt.value = NwcBalanceCache.forLink(uri)?.atMillis
                _balanceError.value = null
                balanceTimedOut = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: NWCWalletException) {
                // Answered, but won't share the balance (a pay-only link),
                // unless it is a Zeus link that expired or was deleted (Z1).
                _balanceError.value = WalletAppText.ZEUS_EXPIRED.takeIf { WalletAppText.isExpired(linkedApp(), e) }
            } catch (e: NWCTimeoutException) {
                balanceTimedOut = true
                _balanceError.value = WalletAppText.readTimeout(linkedApp())
            } catch (e: Exception) {
                _balanceError.value = "Couldn't read the balance: ${e.message ?: "no reply"}"
            }
        }
    }

    /** Pull to refresh: the balance first, then history (one wake answers both). */
    fun pullToRefresh() {
        if (config.value.nwcURI.isNullOrBlank() || _refreshing.value) return
        _refreshing.value = true
        refreshBalance()
        loadHistory(reset = true)
        viewModelScope.launch {
            balanceJob?.join()
            while (_historyLoading.value) delay(200)
            _refreshing.value = false
        }
    }

    fun clearMessages() { _error.value = null; _message.value = null }

    // ── Lightning operations ──────────────────────────────────────
    fun createInvoice(amountSats: Long, description: String) {
        if (amountSats <= 0 || _busy.value) return
        viewModelScope.launch {
            _busy.value = true; _error.value = null
            try {
                _generatedInvoice.value = nwcService.makeInvoice(amountSats * 1000, description.ifBlank { null })
            } catch (e: Exception) {
                _error.value = e.message ?: "Could not create invoice"
            } finally { _busy.value = false }
        }
    }

    fun clearInvoice() { _generatedInvoice.value = null }

    /** Changes when a payment gets no clear answer, or one ends. The dialogs warn about [unclearNow]. */
    val unclearPayments: StateFlow<List<WalletPayments.Unclear>> = payments.unclear

    /** The [unclearPayments] still recent enough to go through. */
    fun unclearNow(): List<WalletPayments.Unclear> = payments.current()

    /** [warned]: the dialog showed the warning about [unclearNow]. */
    fun payInvoice(bolt11: String, warned: Boolean) {
        val invoice = bolt11.trim()
        if (invoice.isEmpty() || _busy.value) return
        val what = (Bolt11.amount(invoice) as? Bolt11Amount.Sats)?.let { "${"%,d".format(it.sats)} sats" } ?: "an invoice"
        follow(payments.pay(what, "Payment sent", warned) { invoice }) {}
    }

    /**
     * Pays a resolved LNURL-pay / lightning address. [onSent] runs once the payment went through, or
     * may still: the Send box keeps its text only when nothing was paid.
     */
    fun payLnurl(
        pay: LNURLPayResponse,
        amountMsat: Long,
        recipient: String,
        comment: String,
        warned: Boolean,
        onSent: () -> Unit,
    ) {
        if (_busy.value) return
        val what = "${"%,d".format(amountMsat / 1000)} sats to $recipient"
        val wallet = PayingWallet.of(configStore.config.value)
        val started = payments.pay(what, "Sent $what.", warned) {
            val invoice = LNURLService.fetchInvoice(
                callback = pay.callback,
                amountMsat = amountMsat,
                comment = comment.trim().ifEmpty { null },
            )
            // LUD-06: never pay an invoice for a different amount than the
            // one asked for — a service that swaps it is either broken or
            // stealing. Exact msat: whole sats would let it add up to 999.
            if (Bolt11.msat(invoice) != amountMsat) {
                throw WalletPayments.NothingSent("$recipient returned an invoice for a different amount, so nothing was sent.")
            }
            // The wallet linked at the tap pays, never one linked while the invoice was fetched.
            if (!wallet.holds(configStore.config.value)) throw WalletPayments.NothingSent(NWCWalletChangedException.WORDS)
            invoice
        }
        follow(started, onSent)
    }

    /** Updates this page when [payment] ends. The payment and its result pill don't depend on the page ([WalletPayments]). */
    private fun follow(payment: Deferred<WalletPayments.Outcome>?, onSent: () -> Unit) {
        payment ?: return
        viewModelScope.launch {
            val outcome = payment.await()
            if (outcome is WalletPayments.Outcome.NotPaid) return@launch
            onSent()
            // Look again once a late settlement has had a moment to land.
            if (outcome == WalletPayments.Outcome.MayStillPay) delay(5_000)
            refreshBalance()
            loadHistory(reset = true)
        }
    }

    /** LNURL-withdraw: make an invoice on our wallet and hand it to the service. */
    fun withdrawLnurl(
        withdraw: LNURLWithdrawResponse,
        amountMsat: Long,
        sender: String,
        onReceived: () -> Unit,
    ) {
        if (_busy.value) return
        val sats = amountMsat / 1000
        viewModelScope.launch {
            _busy.value = true; _error.value = null; _message.value = null
            try {
                val invoice = nwcService.makeInvoice(amountMsat, withdraw.defaultDescription)
                LNURLService.submitWithdraw(withdraw, invoice)
                _message.value = "$sender is sending you ${"%,d".format(sats)} sats. " +
                    "It shows up in History once it lands."
                onReceived()
            } catch (e: Exception) {
                _error.value = e.message ?: "Withdrawal failed"
                return@launch
            } finally { _busy.value = false }
            // The service pays asynchronously; look again once it has had a moment.
            delay(4_000)
            refreshBalance()
            loadHistory(reset = true)
        }
    }

    // ── History ───────────────────────────────────────────────────
    fun loadHistory(reset: Boolean) {
        if (config.value.nwcURI.isNullOrBlank()) return
        if (_historyLoading.value) {
            // A payment just finished while a page was loading: refresh after.
            if (reset) historyRefreshPending = true
            return
        }
        _historyLoading.value = true
        _historyError.value = null
        val offset = if (reset) 0 else _transactions.value.size
        _historyErrorAtEnd.value = offset > 0
        viewModelScope.launch {
            // One after the other: the balance read wakes a sleeping wallet,
            // and its listener then answers history within the same window.
            val job = balanceJob
            val waited = job?.isActive == true
            job?.join()
            if (waited && balanceTimedOut) {
                // The wallet just slept through the balance read; asking again
                // now would only add another wait. Pull to refresh tries both.
                _historyError.value = WalletAppText.readTimeout(linkedApp())
                _historyLoading.value = false
                historyRefreshPending = false
                return@launch
            }
            try {
                val page = nwcService.listTransactions(limit = HISTORY_PAGE_SIZE, offset = offset)
                _transactions.value = if (reset) page else WalletTransaction.merge(_transactions.value, page)
                payments.seenInHistory(page)
                resolveZaps(page)
                _canLoadMoreHistory.value = page.size >= HISTORY_PAGE_SIZE
                _historyUnsupported.value = false
            } catch (e: NWCWalletException) {
                if (WalletAppText.isExpired(linkedApp(), e)) _historyError.value = WalletAppText.ZEUS_EXPIRED
                else if (e.isUnsupported) _historyUnsupported.value = true
                else _historyError.value = "Couldn't load history: ${e.message}"
            } catch (e: CancellationException) {
                throw e
            } catch (e: NWCTimeoutException) {
                _historyError.value = WalletAppText.readTimeout(linkedApp())
            } catch (e: Exception) {
                _historyError.value = "Couldn't load history: ${e.message}"
            } finally { _historyLoading.value = false }
            if (historyRefreshPending) {
                historyRefreshPending = false
                loadHistory(reset = true)
            }
        }
    }

    /** Looks up who each zap on this page came from, without holding up the list. */
    private fun resolveZaps(page: List<WalletTransaction>) {
        val me = nostrService.activeHexPubkey
        viewModelScope.launch {
            val found = try {
                zapHistoryService.lookup(page, me)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                return@launch
            }
            _zapDetails.value = _zapDetails.value + found.details
            _zapPosts.value = _zapPosts.value + found.posts
        }
    }

    private companion object {
        const val HISTORY_PAGE_SIZE = 20
    }

}
