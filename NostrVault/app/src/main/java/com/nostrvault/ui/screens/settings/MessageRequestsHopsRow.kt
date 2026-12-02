package com.nostrvault.ui.screens.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.nostrvault.data.model.DMTrust
import dagger.hilt.android.EntryPointAccessors

/**
 * Who Can Reach You › Message requests: how many hops out someone may be and
 * still land in your Messages inbox; everyone further waits under Requests
 * ([DMTrust.trustedWithin]). Hops 3-5 come from the desktop Vault's rank
 * file; without one the row says they count as 2. App-side only, so it
 * never restarts the relay. Same setting on Apple and web.
 */
@Composable
internal fun MessageRequestsHopsRow(hops: Int, onChange: (Int) -> Unit) {
    val context = LocalContext.current
    val store = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, DiscoveryReachEntryPoint::class.java)
            .discoveryReachStore()
    }
    val rank by store.copy.collectAsState()
    val shown = hops.coerceIn(DMTrust.HOPS)
    StepperRow(
        "Message requests", shown, DMTrust.HOPS, 1,
        valueText = if (shown == 1) "1 hop" else "$shown hops",
        onChange = onChange,
    )
    Caption(MessageRequestsWords.caption(shown, hasRank = rank != null))
}

/** The Message requests row's words. */
internal object MessageRequestsWords {
    fun caption(hops: Int, hasRank: Boolean): String {
        val reach = when (DMTrust.hopsInUse(hops, hasRank)) {
            1 -> "the people you follow"
            2 -> "the people you follow and the people they follow"
            else -> "people up to ${DMTrust.hopsInUse(hops, hasRank)} hops from you"
        }
        val base = "Messages from $reach reach your inbox. Everyone else waits under Requests, without a notification."
        return if (hops > 2 && !hasRank) {
            "$base Hops 3 to 5 need the ranking from Nostr Vault on your desktop; until then this counts as 2 hops."
        } else base
    }
}
