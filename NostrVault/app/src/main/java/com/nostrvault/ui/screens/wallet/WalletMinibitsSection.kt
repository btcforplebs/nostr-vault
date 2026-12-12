package com.nostrvault.ui.screens.wallet

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * The wallet the Wallet screen recommends (NWC is the only way to add one,
 * Logen 2026-12-11): Minibits with a Recommended badge and "Get Minibits" from Google Play or
 * Zapstore (the two Android sources minibits.cash lists).
 */
@Composable
internal fun WalletMinibitsSection() {
    val colors = LocalNostrVaultColors.current
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Minibits", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.width(8.dp))
        Text(
            "Recommended",
            color = OnAccent,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .clip(RoundedCornerShape(50))
                .background(colors.primary)
                .padding(horizontal = 8.dp, vertical = 2.dp),
        )
    }
    Spacer(Modifier.height(4.dp))
    Text(
        "A free bitcoin wallet for your phone that works with zaps. Get it, set it up, then connect it here.",
        color = SecondaryText,
        fontSize = 13.sp,
    )
    Spacer(Modifier.height(12.dp))
    Text("Get Minibits", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(6.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(
            onClick = { openStore(context, Minibits.PLAY_APP, Minibits.GOOGLE_PLAY) },
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Google Play") }
        Button(
            onClick = { openStore(context, null, Minibits.ZAPSTORE) },
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Zapstore") }
    }
}

/** How to get the connection link out of Minibits. */
@Composable
internal fun MinibitsConnectSteps() {
    listOf(
        "Open Minibits and tap Got it, take me to the wallet. When it asks to send notifications, tap Allow.",
        "In Minibits, open Settings › Nostr Wallet Connect › Add. Name it Nostr Vault, set a daily limit of 1000 and tap Save.",
        "On the new row, tap the QR icon, then the copy icon (or the share icon › Nostr Vault).",
        "Come back and tap Paste link from Minibits.",
    ).forEachIndexed { i, step ->
        Row(Modifier.padding(vertical = 2.dp)) {
            Text("${i + 1}.", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.width(18.dp))
            Text(step, color = SecondaryText, fontSize = 13.sp)
        }
    }
}

/** Any other wallet that speaks Nostr Wallet Connect. */
@Composable
internal fun OtherWalletSection() {
    Text("Other wallet", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(4.dp))
    Text(
        "Already use another wallet with Nostr Wallet Connect (NWC)? Copy its connection link from that app and " +
            "paste it in the same box above.",
        color = SecondaryText,
        fontSize = 13.sp,
    )
}

/** Minibits, the wallet the Wallet screen recommends (links from minibits.cash). */
internal object Minibits {
    const val PLAY_APP = "market://details?id=com.minibits_wallet"
    const val GOOGLE_PLAY = "https://play.google.com/store/apps/details?id=com.minibits_wallet"
    const val ZAPSTORE = "https://zapstore.dev/apps/com.minibits_wallet"
}

/**
 * Opens a store page outside the app, so the Play Store or Zapstore app takes
 * it when installed (the in-app browser can't install anything): [app] first
 * when given, then [web] in whatever handles it.
 */
private fun openStore(context: android.content.Context, app: String?, web: String) {
    for (link in listOfNotNull(app, web)) {
        val intent = android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse(link))
            .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
            return
        } catch (_: android.content.ActivityNotFoundException) {
            // No app for this link: try the next one.
        }
    }
}
