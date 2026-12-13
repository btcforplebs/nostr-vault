package com.nostrvault.ui.notification

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.nostrvault.service.ZeusWait

/**
 * "Waiting for Zeus…" with an Open Zeus button while a zap or payment on a
 * Zeus link has had no reply for a few seconds ([ZeusWait]). Zeus answers
 * NWC only while it is open; coming back to the app sends the same request
 * again if it is still unanswered. The button is hidden when Zeus isn't
 * installed on this phone. Apple twin: Tory's Open Zeus pill.
 */
@Composable
fun ZeusWaitPill(wait: ZeusWait = ZeusWait.shared) {
    // Outside the `showing` check: the pill can turn on while the app is away
    // (Zeus opened by hand), and the return must still count.
    LifecycleEventEffect(Lifecycle.Event.ON_START) { wait.appReturned() }
    val showing by wait.showing.collectAsState()
    if (!showing) return
    val context = LocalContext.current
    val installed = remember { ZeusLauncher.isInstalled(context) }
    PillSlot("zeusWait", PillLevel.RESULT) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(PillStyle.innerGap),
            modifier = Modifier
                .pillCapsule(PillTone.ACCENT, vertical = if (installed) 0.dp else null)
                .semantics(mergeDescendants = true) {
                    liveRegion = LiveRegionMode.Polite
                    if (installed) {
                        customActions = listOf(CustomAccessibilityAction(ZeusWaitText.OPEN) { ZeusLauncher.open(context); true })
                    }
                },
        ) {
            CircularProgressIndicator(Modifier.size(12.dp), color = PillStyle.textColor, strokeWidth = 1.5.dp)
            PillText(ZeusWaitText.WAITING)
            if (installed) PillButton(ZeusWaitText.OPEN) { ZeusLauncher.open(context) }
        }
    }
}

/** The Open Zeus words, byte for byte Apple's (Tory, nv-ui 2026-12-13). */
object ZeusWaitText {
    const val WAITING = "Waiting for Zeus…"
    const val OPEN = "Open Zeus"
}

/** Opens Zeus: its zeusln: link, else its launcher entry. */
object ZeusLauncher {
    fun isInstalled(context: Context): Boolean =
        context.packageManager.getLaunchIntentForPackage(ZeusWait.PACKAGE) != null

    fun open(context: Context) {
        val link = Intent(Intent.ACTION_VIEW, Uri.parse(ZeusWait.DEEP_LINK))
            .setPackage(ZeusWait.PACKAGE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(link)
        } catch (_: ActivityNotFoundException) {
            context.packageManager.getLaunchIntentForPackage(ZeusWait.PACKAGE)
                ?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                ?.let { runCatching { context.startActivity(it) } }
        }
    }
}
