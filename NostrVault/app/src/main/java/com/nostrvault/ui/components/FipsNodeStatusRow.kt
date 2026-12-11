package com.nostrvault.ui.components

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.fips.FipsNodeProbe
import com.nostrvault.fips.FipsNodeProbeLogic
import com.nostrvault.fips.FipsNodeState
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen

/**
 * The one FIPS line in Mesh settings: "Using FIPS · npub1…" while the FIPS app's node runs, "installed but not
 * running" when idle, an Allow button while Nostr Vault lacks its USE_NODE permission, and nothing when the app isn't
 * there (no install nudge yet). Detection only. Twin of Apple's `FipsNodeStatusRow.swift`.
 *
 * Hook (P5): self-contained so the Your devices screens can embed it with one `FipsNodeStatusRow()` line; it is not
 * placed on a screen in this PR, to stay off the devices-screen lane's files.
 */
@Composable
fun FipsNodeStatusRow(modifier: Modifier = Modifier) {
    val state by FipsNodeProbe.state.collectAsState()
    val line = FipsNodeProbeLogic.statusLine(state) ?: return
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { FipsNodeProbe.check() }
    val spoken = (state as? FipsNodeState.Running)?.let { "Using FIPS, node ${it.npub}, address ${it.address}" } ?: line
    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(Modifier.size(8.dp).background(if (state is FipsNodeState.Running) SuccessGreen else SecondaryText, CircleShape))
        Text(
            line,
            color = SecondaryText,
            fontSize = 13.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).clearAndSetSemantics { contentDescription = spoken },
        )
        if (state == FipsNodeState.NeedsPermission) {
            TextButton(onClick = { ask.launch(FipsNodeProbeLogic.PERMISSION) }) { Text("Allow") }
        }
    }
}
