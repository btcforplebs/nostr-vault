package com.nostrvault.service

import com.nostrvault.relay.HavenConfig

/**
 * The wallet a zap, boost or payment started with, read at the tap. Looking up
 * the address, signing and the invoice take seconds, long enough to disconnect
 * it or link another one: what hasn't been sent by then isn't sent at all,
 * never paid from a wallet nobody chose. Twin: PayingWallet.swift.
 */
class PayingWallet private constructor(
    /** The saved link; it holds the wallet's secret, so this class prints nothing. */
    internal val uri: String?,
    /** The app that pays, for its words. */
    val app: WalletApp,
) {
    /** Whether the linked wallet is still this one. */
    fun holds(now: HavenConfig): Boolean = uri == linkOf(now)

    /**
     * The app to name when the wallet never answered. [WalletApp.OTHER] once its link is gone:
     * nothing proves that it never got the request, so nobody is told to zap again.
     */
    fun appIfUnanswered(now: HavenConfig): WalletApp = if (holds(now)) app else WalletApp.OTHER

    companion object {
        fun of(config: HavenConfig) = PayingWallet(linkOf(config), WalletApp.of(config.nwcURI, config.nwcWalletApp))

        private fun linkOf(config: HavenConfig): String? = config.nwcURI?.takeIf { it.isNotBlank() }
    }
}

/** The wallet from the tap was disconnected or switched before the request went out: nothing was sent. */
class NWCWalletChangedException : NWCNotSentException(WORDS) {
    companion object {
        const val WORDS = "Your wallet was disconnected or switched, so nothing was sent."
    }
}
