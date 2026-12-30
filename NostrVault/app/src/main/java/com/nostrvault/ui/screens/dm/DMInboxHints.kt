package com.nostrvault.ui.screens.dm

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText

/** Requests exist, in one plain line. No count, no colour (Logen, 2026-11-04). */
@Composable
internal fun DMRequestsLine(onShowRequests: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .background(SecondaryGroupedBg)
            .clickable(role = Role.Button, onClick = onShowRequests)
            .padding(horizontal = 16.dp, vertical = 14.dp),
    ) {
        Text(DMInboxHints.REQUESTS, color = SecondaryText, fontSize = 14.sp, modifier = Modifier.weight(1f))
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(18.dp))
    }
}

/** Messages the bunker's relay would turn down unread. Retry can't help, so there is none. Web twin: TooBig. */
@Composable
internal fun DMTooBigLine(count: Int) =
    Text(DMInboxHints.tooBig(count), color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp))

/** Messages a working signer refused twice. Quiet, as most are broken; a real one can still be opened from here. */
@Composable
internal fun DMSetAsideLine(count: Int, onTryAgain: () -> Unit) =
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp)) {
        Text(DMInboxHints.setAside(count), color = SecondaryText, fontSize = 13.sp, modifier = Modifier.weight(1f))
        TextButton(onClick = onTryAgain) { Text("Try again", color = LocalNostrVaultColors.current.primaryText, fontSize = 13.sp) }
    }

/**
 * A relay of yours holds messages back until you sign in, and a bunker or
 * Amber account never signs in unasked (Logen, 2026-11-30). It used to show
 * only on the relay's own page, so the messages were missing without a word.
 */
@Composable
internal fun DMRelaySignInBanner(relays: List<String>, refused: Boolean, amber: Boolean, onSignIn: () -> Unit) =
    SignerBanner(DMInboxHints.signIn(relays), DMSignerWaiting.signInHint(refused, amber, DMInboxHints.SIGN_IN_HINT), "Sign in", onSignIn)

internal object DMInboxHints {
    const val REQUESTS = "Message requests from people outside your web"
    const val SIGN_IN_HINT = "Your signer may ask you to allow it."

    fun signIn(relays: List<String>): String = when (relays.size) {
        1 -> "${host(relays[0])} needs you to sign in before it shows your messages."
        else -> "${relays.size} of your message relays need you to sign in before they show your messages."
    }

    fun tooBig(count: Int): String =
        (if (count == 1) "1 message is" else "$count messages are") + " too big for your signer to open."

    fun setAside(count: Int): String =
        (if (count == 1) "1 message" else "$count messages") + " could not be opened by your signer."

    private fun host(url: String) = url.substringAfter("://").trimEnd('/')
}
