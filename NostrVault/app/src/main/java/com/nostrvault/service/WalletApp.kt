package com.nostrvault.service

/**
 * Which wallet app a linked NWC link came from, so the copy can name it
 * (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §3). Zeus can't be told apart by
 * its link (any relay), so the "Paste link from Zeus" button saves a tag
 * ([HavenConfig.nwcWalletApp]); Minibits is still known by its own relay, so
 * links linked before Zeus keep their Minibits wording. Apple twin:
 * `WalletAppRules.swift`; web: `wallet.js`.
 */
enum class WalletApp(val tag: String?, val displayName: String) {
    ZEUS("zeus", "Zeus"),
    MINIBITS("minibits", "Minibits"),
    OTHER(null, "your wallet");

    companion object {
        /** The app for a link and the tag saved with it: the tag first, then Minibits' relay. */
        fun of(uri: String?, tag: String?): WalletApp = when {
            tag == ZEUS.tag -> ZEUS
            tag == MINIBITS.tag || MinibitsNwc.isMinibits(uri) -> MINIBITS
            else -> OTHER
        }
    }
}

/** The wallet-app copy: Zeus, Minibits, or any other wallet. */
object WalletAppText {
    /** The connect test timed out: nothing was saved. */
    fun connectTimeout(app: WalletApp): String = when (app) {
        WalletApp.ZEUS ->
            "Zeus didn't answer, so the link wasn't saved. Open Zeus, leave it in the background " +
                "(don't swipe it away), and try again. Turn on Persistent Mode in Zeus."
        WalletApp.MINIBITS -> "Minibits didn't answer, so the link wasn't saved. Open Minibits and try again."
        WalletApp.OTHER ->
            "Your wallet didn't answer, so the link wasn't saved. Open your wallet app and try again."
    }

    /** A balance or history read timed out. The last balance stays on screen. */
    fun readTimeout(app: WalletApp): String = when (app) {
        WalletApp.OTHER -> "Your wallet didn't answer. Open your wallet app, then pull to refresh."
        else -> "${app.displayName} didn't answer. Open ${app.displayName}, then pull to refresh."
    }

    /** The wallet never answered the zap and no receipt came in the whole watch: the request was lost. */
    fun zapNeverArrived(app: WalletApp): String = when (app) {
        WalletApp.OTHER ->
            "Your wallet never confirmed this zap and no receipt came. Check your wallet before zapping again."
        else -> "${app.displayName} never got this zap. Open ${app.displayName} and zap again."
    }

    /** The wallet answered a zap with an error that may still settle: its own words, on the pending pill. */
    fun walletSaid(app: WalletApp, words: String): String = when (app) {
        WalletApp.OTHER -> "Your wallet said: $words"
        else -> "${app.displayName} said: $words"
    }

    /** Under the balance: what the wallet's get_balance means, when it isn't the whole wallet. */
    fun spendableNote(app: WalletApp): String? = when (app) {
        WalletApp.ZEUS -> "Zeus shares what's left of the budget you gave Nostr Vault."
        WalletApp.MINIBITS -> "Minibits shares what one mint can pay."
        WalletApp.OTHER -> null
    }

    /** The progress line while the connect test runs. */
    fun checking(app: WalletApp): String = when (app) {
        WalletApp.ZEUS -> "Checking Zeus… This takes a few seconds."
        WalletApp.MINIBITS -> "Waking up Minibits… This can take up to 45 seconds."
        WalletApp.OTHER -> "Asking your wallet… This can take up to 45 seconds."
    }

    /**
     * Z1: Zeus answers RESTRICTED once a connection has expired (1 week by
     * default) and UNAUTHORIZED once it was deleted. Every Zeus connection
     * can read the balance (Wallet Access and Read Only both have
     * get_balance), so on a Zeus link these mean the link is dead, not
     * "pay-only".
     */
    fun isExpired(app: WalletApp, e: NWCWalletException): Boolean =
        app == WalletApp.ZEUS && e.code in setOf("RESTRICTED", "UNAUTHORIZED")

    const val ZEUS_EXPIRED = "Your Zeus connection expired or was deleted. Make a new one in Zeus and paste it."

    /** "Paste link from Zeus" found no link on the clipboard. */
    const val NOTHING_TO_PASTE =
        "No wallet link copied yet. In Zeus, open Menu › Tools › Nostr Wallet Connect service, " +
            "make the Nostr Vault connection, then tap the copy icon."
}
