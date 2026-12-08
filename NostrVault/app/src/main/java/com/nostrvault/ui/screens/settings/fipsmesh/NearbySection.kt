package com.nostrvault.ui.screens.settings.fipsmesh

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.fips.nearby.NearbyLanes
import com.nostrvault.fips.nearby.NearbyLinkService
import com.nostrvault.fips.nearby.NearbyPrefs
import com.nostrvault.ui.theme.SecondaryText

/**
 * Nearby: "Find phones nearby" (fips/nearby/NearbyLinkService), off by default. Asks for the Wi-Fi permission when
 * turned on, and lists the phones it sees with how they were found. Apple twin: the Nearby UI on top of NearbyLink.
 */
@Composable
internal fun NearbySection(meshRunning: Boolean, onChanged: () -> Unit = {}) {
    val context = LocalContext.current
    val enabled by remember { NearbyPrefs.enabled(context) }.collectAsState()
    val snap by NearbyLinkService.snapshot.collectAsState()
    val on = enabled == true

    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (NearbyLanes.canFindWifiPeers(context)) {
            NearbyPrefs.setEnabled(context, true)
            NearbyLinkService.startIfWanted(context)
            onChanged()
        }
    }

    MeshSection("Nearby", footer = NEARBY_FOOTER) {
        MeshSwitchRow(
            "Find phones nearby", "With no internet, over Wi-Fi Direct, a hotspot or Bluetooth", on,
            below = {
                // Logen's line (picked over rotating tags): the advert says this device is here to anyone in range.
                Text(NEARBY_WARNING, color = SecondaryText, fontSize = 13.sp, lineHeight = 18.sp)
                if (on) StatusDot(nearbyLine(meshRunning, snap), snap.state == NearbyLinkService.State.LOOKING, Modifier.padding(top = 2.dp))
            },
        ) { want ->
            if (!want) {
                NearbyPrefs.setEnabled(context, false)
                NearbyLinkService.stop(context)
                onChanged()
            } else if (NearbyLanes.missing(context).isEmpty()) {
                NearbyPrefs.setEnabled(context, true)
                NearbyLinkService.startIfWanted(context)
                onChanged()
            } else {
                ask.launch(NearbyLanes.permissions())
            }
        }
        if (on) {
            for (p in snap.peers) {
                MeshDivider()
                StatusDot(
                    "${p.npub.take(12)}…${p.npub.takeLast(4)} · ${p.lane.label}" + if (p.linked) " · linked" else "",
                    p.linked, Modifier.padding(vertical = 12.dp),
                )
            }
        }
    }
}

internal fun nearbyLine(meshRunning: Boolean, snap: NearbyLinkService.Snapshot): String = when {
    !meshRunning || snap.state == NearbyLinkService.State.WAITING_FOR_MESH -> "Waiting for the mesh to turn on"
    snap.state == NearbyLinkService.State.OFF -> "Starting…"
    snap.lanes.isEmpty() -> "This phone has no nearby radio we can use"
    snap.peers.isEmpty() -> "Looking for nearby phones"
    else -> snap.peers.count { it.linked }.let { n -> "$n of ${snap.peers.size} nearby ${if (snap.peers.size == 1) "phone" else "phones"} linked" }
}

internal const val NEARBY_WARNING = "Nearby devices can see this device is here."

internal const val NEARBY_FOOTER = "Lets your phones reach each other with no internet: over Wi-Fi Direct, Bluetooth, or " +
    "when one phone joins another's hotspot. Only your mesh address is shared, never your account or your location. Anyone " +
    "nearby who is not in My Devices gets the same limits as on the mesh."
