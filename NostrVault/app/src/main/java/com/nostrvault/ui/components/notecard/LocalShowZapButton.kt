package com.nostrvault.ui.components

import androidx.compose.runtime.compositionLocalOf

/**
 * Whether posts show a zap button: [com.nostrvault.service.WalletState.canZap]
 * (a wallet can pay, Wallet › Zaps › "Zap buttons on posts" is on, and the
 * account can sign). Provided once in MainActivity. Off by default, so a
 * screen outside the provider never shows a bolt that can't pay. Read by the
 * action bar under a post (off, it still shows the sats others sent,
 * read-only), the live stream's Zap button and the article reader's Zap pill. Profile zaps don't read it. Not static, so a
 * change redraws only the parts that read it.
 */
val LocalShowZapButton = compositionLocalOf { false }
