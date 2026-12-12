package com.nostrvault.service

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * How Nostr Vault fits Minibits, a phone wallet that sleeps
 * (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md §3). When Minibits isn't open,
 * a push from its server wakes it to answer, and it stays awake for at most
 * 30 s, so the waits here are longer than a wallet that is always on needs.
 * Apple twin: the same names and timings in `NWCService+Call.swift`.
 */
object MinibitsNwc {
    /** The connect test: long enough for a push wake. A link that still doesn't answer is not saved (Logen). */
    const val CONNECT_TEST_MS = 45_000L

    /** Balance, history and invoices: Minibits' 30 s wake window plus the round trip. */
    const val READ_MS = 35_000L

    /** Minibits' only NWC relay; its links always name it. */
    private const val RELAY_HOST = "relay.minibits.cash"

    /** True when [uri] is a Nostr Wallet Connect link (what Minibits' copy and Share give). */
    fun isNwcLink(text: String?): Boolean =
        text?.trim()?.startsWith("nostr+walletconnect:", ignoreCase = true) == true

    /** True when the link talks through Minibits' relay, so the copy can name Minibits. */
    fun isMinibits(uri: String?): Boolean =
        uri?.lowercase()?.contains(RELAY_HOST) == true

    /** The wallet's name for the copy: Minibits, or "your wallet". */
    fun walletName(uri: String?): String = if (isMinibits(uri)) "Minibits" else "your wallet"

    /** The connect test timed out: nothing was saved. */
    fun connectTimeoutText(uri: String?): String =
        if (isMinibits(uri)) {
            "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
        } else {
            "Your wallet didn't answer, so the link wasn't saved. Open your wallet app and try again."
        }

    /** A balance or history read timed out. The last balance stays on screen. */
    fun readTimeoutText(uri: String?): String =
        if (isMinibits(uri)) {
            "Minibits didn't answer. Open Minibits, then pull to refresh."
        } else {
            "Your wallet didn't answer. Open your wallet app, then pull to refresh."
        }

    /**
     * The wallet never answered the zap and no receipt came in the whole
     * watch: the request was lost (for Minibits, the push never woke it).
     */
    fun zapNeverArrivedText(uri: String?): String =
        if (isMinibits(uri)) {
            "Minibits never got this zap. Open Minibits and zap again."
        } else {
            "Your wallet never confirmed this zap and no receipt came. Check your wallet before zapping again."
        }

    /** Under the balance: Minibits' get_balance is the largest single mint, not its total. */
    const val SPENDABLE_NOTE = "Minibits shares what one mint can pay."

    /** "Paste link from Minibits" found no link on the clipboard. */
    const val NOTHING_TO_PASTE =
        "No wallet link copied yet. In Minibits, tap the QR icon on your Nostr Vault connection, then the copy icon."
}

/**
 * The last balance the linked wallet gave, with when, so a wallet that is
 * asleep doesn't blank the number (it stays, with its age). App-wide, since
 * each Wallet page has its own view model. Keyed by the link, so another
 * wallet never shows this one's number.
 */
object NwcBalanceCache {
    data class Entry(val uri: String, val sats: Long, val atMillis: Long)

    private val _last = MutableStateFlow<Entry?>(null)
    val last: StateFlow<Entry?> = _last.asStateFlow()

    fun put(uri: String, sats: Long, now: Long = System.currentTimeMillis()) {
        _last.value = Entry(uri, sats, now)
    }

    fun forLink(uri: String?): Entry? = _last.value?.takeIf { uri != null && it.uri == uri }

    fun clear() { _last.value = null }
}

/**
 * A wallet link shared into Nostr Vault (Minibits' share icon → Nostr Vault).
 * The share sheet leaves it here and opens the Wallet screen, which tests it,
 * or asks first when a wallet is already linked. Nothing is saved from here
 * without that test.
 */
object SharedWalletLink {
    private val _link = MutableStateFlow<String?>(null)
    val link: StateFlow<String?> = _link.asStateFlow()

    /** Keeps [text] when it is a wallet link; false otherwise. */
    fun offer(text: String?): Boolean {
        val t = text?.trim() ?: return false
        if (!MinibitsNwc.isNwcLink(t)) return false
        _link.value = t
        return true
    }

    fun consume(): String? = _link.value?.also { _link.value = null }
}
