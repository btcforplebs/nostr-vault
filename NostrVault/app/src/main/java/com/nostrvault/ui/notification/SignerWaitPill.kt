package com.nostrvault.ui.notification

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.nostrvault.service.NIP46SignRetries
import com.nostrvault.service.SignerWait

/**
 * "Waiting for your signer…" while a bunker sign the person asked for has gone unanswered for 3 s
 * ([SignerWait]). A result-level pill while pending. Once the first try went unanswered and it is being
 * asked again ([NIP46SignRetries]) it says "Still trying your signer…" with Cancel. iOS `SignerWaitPill`.
 */
@Composable
fun SignerWaitPill(wait: SignerWait = SignerWait.shared) {
    val showing by wait.showing.collectAsState()
    val retrying by NIP46SignRetries.retrying.collectAsState()
    if (!showing) return
    PillSlot("signerWait", PillLevel.RESULT) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(PillStyle.innerGap),
            modifier = Modifier
                // The 44 dp Cancel button sets the height when it shows.
                .pillCapsule(PillTone.ACCENT, vertical = if (retrying) 0.dp else null)
                .semantics(mergeDescendants = !retrying) { liveRegion = LiveRegionMode.Polite },
        ) {
            CircularProgressIndicator(Modifier.size(12.dp), color = PillStyle.textColor, strokeWidth = 1.5.dp)
            PillText(if (retrying) STILL_TRYING else "Waiting for your signer…")
            if (retrying) PillButton("Cancel", onClick = NIP46SignRetries::cancelAll)
        }
    }
}

/** Shown once a sign the person asked for went unanswered and is being asked again. */
const val STILL_TRYING = "Still trying your signer…"
