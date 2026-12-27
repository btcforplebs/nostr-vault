package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.remote.LocalTls
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayStatusLine
import com.nostrvault.service.NostrService
import com.nostrvault.service.RelayStatusRecorder
import com.nostrvault.ui.screens.settings.RelaysPageModel.Advanced
import com.nostrvault.ui.theme.*

/**
 * Settings › Relays › Advanced (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §4): the edge cases, none needed for
 * a working account. Used only on this device (look-ups, search, import; never published), Blocked relays (kind
 * 10006, saved and published at once), Check well-known relays for messages ([WellKnownRelaysSection], kept by the engine), a Changed certificate when one is pending, and Start over with recommended
 * relays (fills the Relays page's draft; Save there publishes it). Shares [viewModel] with [RelaysSimpleScreen], so
 * its edits wait for that page's Save. Replaces the job grid (RelayMatrixScreen). Twin of web
 * `screens/settings/RelaysAdvanced.jsx` and Apple `RelaysAdvancedView.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RelaysAdvancedScreen(
    onBack: () -> Unit,
    onOpenRelay: (url: String) -> Unit,
    viewModel: RelayMatrixViewModel,
) {
    val cfg by viewModel.config.collectAsState()
    val state by viewModel.draft.collectAsState()
    val checking by viewModel.checking.collectAsState()
    val results by viewModel.results.collectAsState()
    val statuses by RelayStatusRecorder.statuses.collectAsState()
    val refused by LocalTls.refused.collectAsState()
    val accent = LocalNostrVaultColors.current.primary
    val byKey = remember(statuses) { RelayStatusLine.byMatrixKey(statuses.values) }
    val locked = state == null || checking
    var startingOver by remember { mutableStateOf(false) }

    val device = state?.let { s -> RelayDraft.rows(s).filter { it.entry.section == RelayDraft.Section.DEFAULTS && !it.removed && it.jobs.isNotEmpty() } }.orEmpty()

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(Advanced.TITLE, fontWeight = FontWeight.Bold) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            // 1. Used only on this device
            item(key = "devH") { RelaysSectionHeader(Advanced.DEVICE) }
            if (device.isEmpty()) item(key = "devNone") { RelaysNote(Advanced.DEVICE_EMPTY, SecondaryText, 14.sp) }
            items(device, key = { "d" + it.entry.key }) { row ->
                val line = RelayStatusLine.line(byKey[row.entry.key], results[row.entry.key].asLine())
                AdvancedRow(
                    name = RelayMatrix.label(row.entry.url), sub = RelaysPageModel.deviceUses(row.jobs), dot = line.dot,
                    action = RelaysPageModel.Words.REMOVE, enabled = !locked,
                    onOpen = { onOpenRelay(row.entry.url) }, onAction = { viewModel.remove(row.entry.key) },
                )
            }
            if (state != null && state!!.draft.search.isEmpty()) {
                item(key = "noSearch") {
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                        Text(Advanced.NO_SEARCH, color = SlowAmber, fontSize = 13.sp, modifier = Modifier.weight(1f))
                        OutlinedButton(onClick = viewModel::resetSearch, enabled = !locked) { Text(Advanced.USE_DEFAULT, color = accent) }
                    }
                }
            }
            item(key = "devF") { RelaysNote(Advanced.deviceFooter(RelayMatrix.label(NostrService.PROFILE_RELAYS.first()))) }

            item(key = "wellKnownH") { RelaysSectionHeader("Messages") }
            item(key = "wellKnown") { WellKnownRelaysSection() }

            // 2. Blocked relays
            item(key = "blkH") { RelaysSectionHeader(Advanced.BLOCKED) }
            if (cfg.blockedRelays.isEmpty()) item(key = "blkNone") { RelaysNote(Advanced.BLOCKED_EMPTY, SecondaryText, 14.sp) }
            items(cfg.blockedRelays, key = { "b$it" }) { url ->
                AdvancedRow(
                    name = RelayMatrix.label(url), sub = null, dot = null, action = Advanced.UNBLOCK, enabled = true,
                    onOpen = null, onAction = { viewModel.unblock(url) },
                )
            }
            item(key = "blkF") { RelaysNote(Advanced.BLOCKED_FOOTER) }

            // 3. Changed certificate, only while one is pending
            if (refused.isNotEmpty()) {
                item(key = "certH") { RelaysSectionHeader(Advanced.CERT) }
                items(refused, key = { "c$it" }) { hostPort ->
                    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                        Text(Advanced.certBody(hostPort), color = PrimaryText, fontSize = 14.sp)
                        Row(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = { LocalTls.forget(hostPort) },
                                colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
                            ) { Text(Advanced.TRUST) }
                            OutlinedButton(enabled = !locked, onClick = {
                                state?.let { s -> RelayDraft.rows(s).filter { hostPortOf(it.entry.url) == hostPort }.forEach { viewModel.remove(it.entry.key) } }
                            }) { Text(Advanced.CERT_REMOVE, color = ErrorRed) }
                        }
                    }
                }
            }

            // 4. Start over
            item(key = "start") {
                OutlinedButton(
                    onClick = { startingOver = true }, enabled = !locked,
                    modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 24.dp, bottom = 32.dp),
                ) { Text(Advanced.START_OVER, color = ErrorRed) }
            }
        }
    }

    if (startingOver) {
        AlertDialog(
            onDismissRequest = { startingOver = false },
            text = { Text(Advanced.START_OVER_CONFIRM) },
            confirmButton = {
                TextButton(onClick = { viewModel.useRecommended(); startingOver = false; onBack() }) { Text(Advanced.START_OVER_BUTTON, color = ErrorRed) }
            },
            dismissButton = { TextButton(onClick = { startingOver = false }) { Text(RelaysPageModel.Health.CANCEL) } },
        )
    }
}

/** "host:port" as [LocalTls] records a refused certificate; wss without a port is 443. */
internal fun hostPortOf(url: String): String? = runCatching {
    val uri = java.net.URI(url)
    val host = uri.host ?: return null
    "$host:${if (uri.port > 0) uri.port else 443}"
}.getOrNull()

@Composable
private fun AdvancedRow(
    name: String,
    sub: String?,
    dot: RelayStatusLine.Dot?,
    action: String,
    enabled: Boolean,
    onOpen: (() -> Unit)?,
    onAction: () -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 2.dp, bottom = 2.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.weight(1f).then(if (onOpen != null) Modifier.clickable(onClick = onOpen) else Modifier).padding(vertical = 6.dp)
                .semantics(mergeDescendants = true) { contentDescription = listOfNotNull(name, sub, onOpen?.let { "opens relay page" }).joinToString(", ") },
        ) {
            if (dot != null) RelayDot(dot)
            Column(Modifier.weight(1f).padding(start = if (dot != null) 10.dp else 0.dp)) {
                Text(name, color = PrimaryText, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (sub != null) Text(sub, color = SecondaryText, fontSize = 12.sp)
            }
        }
        TextButton(onClick = onAction, enabled = enabled) { Text(action, color = if (action == Advanced.UNBLOCK) LocalNostrVaultColors.current.primary else ErrorRed) }
    }
}
