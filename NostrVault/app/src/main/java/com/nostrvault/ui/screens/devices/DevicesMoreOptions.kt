package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.fips.FipsMeshSettings
import com.nostrvault.fips.MyDevicesRules
import com.nostrvault.ui.screens.settings.desktopvaults.AddDesktopVaultSheet
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsViewModel
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.delay

/**
 * Your devices › More options (devices flow §2.2): the technical parts, once each. Connect to my devices (the old
 * Mesh switch, Q2: [DevicesDefaults.LINK_SWITCH_IN_MORE_OPTIONS]), this device's ID, Add by ID, a computer by its web
 * address, Find phones nearby, Meeting points (finder relays), Helper server (middle server) and Reset. Replaces Mesh ›
 * Advanced. Apple twin: `DevicesMoreOptions.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesMoreOptions(
    onBack: () -> Unit,
    /** Add by ID: the two-scan sheet, whose every step has Paste instead. */
    onPair: () -> Unit,
    viewModel: FipsMeshViewModel = hiltViewModel(),
    vaults: DesktopVaultsViewModel = hiltViewModel(),
) {
    val settings by viewModel.settings.collectAsState()
    val busy by viewModel.busy.collectAsState()
    val status by viewModel.status.collectAsState()
    val devices by viewModel.devices.collectAsState()
    val lastError by viewModel.lastError.collectAsState()
    val colors = LocalNostrVaultColors.current
    val clipboard = LocalClipboardManager.current
    var draft by rememberSaveable { mutableStateOf("") }
    var showAddByAddress by remember { mutableStateOf(false) }
    // What the engine runs with: the user's list, or the three every Nostr Vault starts with.
    val relays = settings.engineFinderRelays

    LaunchedEffect(status.running) {
        while (status.running) {
            delay(2000)
            viewModel.refresh()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(DevicesRules.MORE_OPTIONS) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText, navigationIconContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            if (DevicesDefaults.LINK_SWITCH_IN_MORE_OPTIONS) {
                MeshSection(null, footer = CONNECT_FOOTER) {
                    MeshSwitchRow(
                        CONNECT, null, status.running, enabled = viewModel.isAvailable,
                        below = { StatusDot(connectLine(status.running, devices.count { it.reached }, devices.size), status.running, Modifier.padding(top = 2.dp)) },
                        onChange = viewModel::setEnabled,
                    )
                }
                lastError?.let { MeshFooter(it, ErrorRed) }
                if (!viewModel.isAvailable) MeshFooter(NOT_AVAILABLE, ErrorRed)
            }

            MeshSection("This device's ID", footer = ID_FOOTER) {
                val npub = status.npub
                Text(npub ?: "Shown once Connect to my devices is on.", color = PrimaryText, fontSize = 13.sp,
                    fontFamily = if (npub != null) FontFamily.Monospace else null, lineHeight = 18.sp, modifier = Modifier.padding(top = 12.dp))
                if (npub != null) {
                    TextButton(onClick = { clipboard.setText(AnnotatedString(npub)) }) {
                        Icon(NostrVaultIcons.Copy, contentDescription = null); Spacer(Modifier.width(6.dp)); Text("Copy")
                    }
                } else {
                    Spacer(Modifier.height(12.dp))
                }
            }

            MeshSection(null) {
                MeshValueRow("Add by ID", "", chevron = true, onClick = onPair)
                MeshDivider()
                MeshValueRow("Add a computer by its web address", "", chevron = true, onClick = { showAddByAddress = true })
            }

            NearbySection(status.running, viewModel::applyNearby)

            MeshSection(
                "Meeting points",
                footer = "Your devices post where they are here, so the others can find them. They see this phone's IP address the way any relay does. One must stay.",
            ) {
                relays.forEach { r ->
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                        Text(r, color = PrimaryText, fontSize = 13.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f).padding(vertical = 14.dp))
                        // The last one stays: with none, devices could not find each other.
                        TextButton(onClick = { viewModel.setFinderRelays(relays - r) }, enabled = !busy && relays.size > 1) { Text("Remove", fontSize = 13.sp) }
                    }
                    MeshDivider()
                }
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    OutlinedTextField(
                        value = draft, onValueChange = { draft = it }, singleLine = true,
                        placeholder = { Text("wss://…", fontFamily = FontFamily.Monospace, fontSize = 13.sp) },
                        textStyle = LocalTextStyle.current.copy(fontFamily = FontFamily.Monospace, fontSize = 13.sp),
                        isError = draft.isNotBlank() && !MyDevicesRules.isFinderRelay(draft),
                        modifier = Modifier.weight(1f).padding(vertical = 8.dp),
                    )
                    TextButton(
                        onClick = { viewModel.setFinderRelays(relays + draft.trim()); draft = "" },
                        enabled = !busy && MyDevicesRules.isFinderRelay(draft) && draft.trim() !in relays,
                    ) { Text("Add") }
                }
            }

            MeshSection("Helper server", footer = HELPER_FOOTER) {
                MIDDLE_SERVERS.forEachIndexed { i, (key, label) ->
                    if (i > 0) MeshDivider()
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()
                        .clickable(enabled = !busy) { viewModel.setMiddleServer(key) }.padding(vertical = 14.dp)) {
                        Text(label, color = PrimaryText, fontSize = 16.sp, modifier = Modifier.weight(1f))
                        if (settings.middleServer == key) Icon(Icons.Filled.Check, contentDescription = "Selected", tint = colors.primary)
                    }
                }
            }

            MeshSection(null) {
                Text("Reset connection settings", color = colors.primaryText, fontSize = 16.sp,
                    modifier = Modifier.fillMaxWidth().clickable(enabled = !busy) { viewModel.resetAdvanced() }.padding(vertical = 14.dp))
            }
            Spacer(Modifier.height(24.dp))
        }
    }
    if (showAddByAddress) {
        AddDesktopVaultSheet(vaults, onPair = { showAddByAddress = false; onPair() }, onDismiss = { showAddByAddress = false })
    }
}

/** "On · 2 of 3 connected", "On", "Off". */
internal fun connectLine(on: Boolean, connected: Int, total: Int): String = when {
    !on -> "Off"
    total == 0 -> "On"
    else -> "On · $connected of $total connected"
}

internal const val CONNECT = "Connect to my devices"
internal const val CONNECT_FOOTER = "Adding a device turns this on. Off: this phone stops copying with your devices and " +
    "they can't reach it until you turn it on again."
internal const val ID_FOOTER = "For a device that can't scan, such as a home box: add this ID there. Phones, tablets and " +
    "computers use Add a device instead."
internal const val HELPER_FOOTER = "How this phone reaches anyone who isn't one of your devices: the photos of people " +
    "you follow, a browser, and visitors to your spare phone. They never get this phone's address; the helper server " +
    "does see it. With None, follows' photos load from their web addresses instead, a browser only connects on the " +
    "same network, and the spare phone takes no visitors."

internal val MIDDLE_SERVERS = listOf(
    FipsMeshSettings.MIDDLE_PUBLIC to "Public helper servers",
    FipsMeshSettings.MIDDLE_NONE to "None",
)
