package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.WalletApp
import com.nostrvault.service.WalletAppText
import com.nostrvault.ui.theme.SecondaryText

/**
 * Under the Spendable balance: what the wallet's number is (Zeus: the budget
 * left; Minibits: one mint's balance, M6), and, when the wallet didn't answer the last read, what to do with
 * the last balance's age (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md M2, M6).
 * Apple twin: the same lines in `WalletNWCCard.swift`.
 */
@Composable
internal fun WalletBalanceNote(viewModel: WalletViewModel) {
    val config by viewModel.config.collectAsState()
    val error by viewModel.balanceError.collectAsState()
    val at by viewModel.balanceAt.collectAsState()
    val balance by viewModel.lightningBalance.collectAsState()
    WalletAppText.spendableNote(WalletApp.of(config.nwcURI, config.nwcWalletApp))?.let {
        Text(it, color = SecondaryText, fontSize = 12.sp)
    }
    error?.let { e ->
        val age = at?.takeIf { balance != null }?.let { " Balance from ${balanceAge(it)}." }.orEmpty()
        Text(e + age, color = MaterialTheme.colorScheme.error, fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp))
    }
}

/** "just now", "5 min ago", "2 h ago", "3 days ago". */
internal fun balanceAge(atMillis: Long, now: Long = System.currentTimeMillis()): String {
    val minutes = ((now - atMillis).coerceAtLeast(0) / 60_000)
    return when {
        minutes < 1 -> "just now"
        minutes < 60 -> "$minutes min ago"
        minutes < 60 * 24 -> "${minutes / 60} h ago"
        else -> "${minutes / (60 * 24)} days ago"
    }
}
