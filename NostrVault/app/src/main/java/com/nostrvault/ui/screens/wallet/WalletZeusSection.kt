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
 * Logen 2026-12-11): Zeus with a Recommended badge and "Get Zeus" from Google
 * Play or Zapstore (Logen 2026-12-13, RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §4).
 * Minibits is listed only under Other wallets. Apple twin: the zeus section of
 * `WalletNWCConnectView.swift`.
 */
@Composable
internal fun WalletZeusSection() {
    val colors = LocalNostrVaultColors.current
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("Zeus", color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.Bold)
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
        "A free bitcoin wallet that works with zaps and grows with you, from a simple ecash wallet to your own node. " +
            "Get it, set it up, then connect it here.",
        color = SecondaryText,
        fontSize = 13.sp,
    )
    Spacer(Modifier.height(12.dp))
    Text("Get Zeus", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(6.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Button(
            onClick = { openStore(context, Zeus.PLAY_APP, Zeus.GOOGLE_PLAY) },
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Google Play") }
        Button(
            onClick = { openStore(context, null, Zeus.ZAPSTORE) },
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary, contentColor = OnAccent),
            modifier = Modifier.weight(1f),
        ) { Text("Zapstore") }
    }
}

/** How to get the connection link out of Zeus (its own button names, Zeus locales/en.json). */
@Composable
internal fun ZeusConnectSteps() {
    listOf(
        "Open Zeus, create a wallet and add at least 1,000 sats.",
        "In Zeus, open Menu › Tools › Nostr Wallet Connect service › +. Name it Nostr Vault, choose Wallet Access, " +
            "set Budget 1000, Budget Renewal Daily and Connection expiration Never. Tap Create Connection.",
        "Tap the copy icon (or the share icon › Nostr Vault).",
        "Come back and tap Paste link from Zeus.",
    ).forEachIndexed { i, step ->
        Row(Modifier.padding(vertical = 2.dp)) {
            Text("${i + 1}.", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.width(18.dp))
            Text(step, color = SecondaryText, fontSize = 13.sp)
        }
    }
}

/**
 * Zeus only answers in the background on Android with Persistent Mode on,
 * which is off by default and needs a restart (spec §1, Logen default 3).
 */
@Composable
internal fun ZeusPersistentModeCard() {
    val colors = LocalNostrVaultColors.current
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(colors.primary.copy(alpha = 0.10f))
            .padding(12.dp),
    ) {
        Text("Keep Zeus listening", color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(4.dp))
        Text(
            "Zeus must have Persistent Mode on to answer Nostr Vault while it's in the background. In Zeus, open " +
                "Menu › Tools › Nostr Wallet Connect service, turn on Persistent Mode, then restart Zeus. " +
                "A Zeus notification stays in the bar; that's what keeps zaps working.",
            color = SecondaryText,
            fontSize = 13.sp,
        )
    }
}

/** Any other wallet that speaks Nostr Wallet Connect, Minibits among them. */
@Composable
internal fun OtherWalletSection() {
    Text("Other wallets", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    Spacer(Modifier.height(4.dp))
    Text(
        "Already use another wallet with Nostr Wallet Connect (NWC), such as Minibits? Copy its connection link " +
            "from that app and paste it in the box above.",
        color = SecondaryText,
        fontSize = 13.sp,
    )
}

/** Zeus, the wallet the Wallet screen recommends (links from Zeus' README). */
internal object Zeus {
    const val PLAY_APP = "market://details?id=app.zeusln.zeus"
    const val GOOGLE_PLAY = "https://play.google.com/store/apps/details?id=app.zeusln.zeus"
    const val ZAPSTORE =
        "https://zapstore.dev/apps/naddr1qvzqqqr7pvpzqdxj75n57x2clnfvkfrrm2l2mhu2y8uy4njzg8dg3qprhuzueqy4qq8kzurs9eax2atnd3hzu7n9w4essgljvy"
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
