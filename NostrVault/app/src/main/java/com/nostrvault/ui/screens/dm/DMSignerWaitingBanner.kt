package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Key
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/** iOS DMInboxView signerWaitingBanner: what the signer hasn't opened, and a Retry. */
@Composable
internal fun DMSignerWaitingBanner(count: Int, amber: Boolean, onRetry: () -> Unit) =
    SignerBanner(DMSignerWaiting.text(count), if (amber) DMSignerWaiting.HINT else DMSignerWaiting.BUNKER_HINT, "Retry", onRetry)

/** The phone's own /chat relay waits for a login Amber must ask about (#2901): nothing opens Amber but this tap. */
@Composable
internal fun DMChatSignInBanner(refused: Boolean, onSignIn: () -> Unit) =
    SignerBanner(DMSignerWaiting.SIGN_IN_TEXT, DMSignerWaiting.signInHint(refused, amber = true, DMSignerWaiting.SIGN_IN_HINT), "Sign in", onSignIn)

@Composable
internal fun SignerBanner(text: String, hint: String, action: String, onAction: () -> Unit) {
    val orange = Color(0xFFFF9500) // iOS .orange
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(orange.copy(alpha = 0.12f))
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        Icon(Icons.Filled.Key, contentDescription = null, tint = orange, modifier = Modifier.size(15.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(text, color = PrimaryText, fontSize = 13.sp)
            // Android's own line: Retry asks Amber silently, so it only works
            // once auto-sign is on (iOS asks again through its normal path).
            Text(hint, color = SecondaryText, fontSize = 12.sp)
        }
        Spacer(Modifier.width(8.dp))
        TextButton(onClick = onAction) {
            Text(action, color = LocalNostrVaultColors.current.primaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

internal object DMSignerWaiting {
    enum class Banner { NONE, SIGN_IN, MESSAGES }

    /** Which banner Messages shows. The login comes first: without it no message arrives to be opened. */
    fun banner(signInWaiting: Boolean, blocked: Boolean, pending: Int): Banner = when {
        signInWaiting -> Banner.SIGN_IN
        blocked && pending > 0 -> Banner.MESSAGES
        else -> Banner.NONE
    }

    const val SIGN_IN_TEXT = "Sign in to load the messages saved on this phone."
    const val SIGN_IN_HINT = "Amber will ask you. Allow it always, and you won't need to tap here again."

    // Amber's own words, as its page for Nostr Vault shows them (7.3). It keeps a "no" even when you connect again.
    // A relay can have a sign-in card of its own, and its no beats the one for all relays: hence "every".
    const val HINT = "In Amber, open Nostr Vault and set Decrypt events and Decrypt text messages to Allow, Always. Then tap Retry."
    const val AMBER_REFUSED = "Amber didn't allow it. In Amber, open Nostr Vault and set every Sign Client authentication to Allow, Always. Then tap Sign in."
    const val SIGNER_REFUSED = "Your signer didn't allow it. Allow Nostr Vault to sign in there, then tap Sign in."
    const val BUNKER_HINT = "Check that your signer is on and allows Nostr Vault to decrypt, then tap Retry."

    /** [usual], or after a no what to change in the signer. */
    fun signInHint(refused: Boolean, amber: Boolean, usual: String): String =
        if (!refused) usual else if (amber) AMBER_REFUSED else SIGNER_REFUSED

    /** iOS wording, word for word. */
    fun text(count: Int): String =
        if (count == 1) "1 message is waiting for your signer to open it."
        else "$count messages are waiting for your signer to open them."
}
