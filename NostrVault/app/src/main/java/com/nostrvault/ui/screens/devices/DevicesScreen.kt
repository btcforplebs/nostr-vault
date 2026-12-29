package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.QrCode2
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.ui.screens.nsitehost.NsiteHostSection
import com.nostrvault.ui.screens.settings.MeshSyncViewModel
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsViewModel
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.delay

/**
 * Your devices (RESEARCH NV_V35_DEVICES_DASHBOARD_FLOW §2.2): one list of your devices, where a desktop Vault and a
 * linked device are one row, one Add a device, This phone, and More options. Every row opens its device's page.
 * Replaces Your Devices, Mesh and Desktop Vaults. Apple twin: `Views/Devices/DevicesPage.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesScreen(
    onBack: () -> Unit,
    onOpenDevice: (String) -> Unit,
    /** A computer reached only at a web address has no device ID: its page goes by the Vault's id. */
    onOpenVault: (String) -> Unit,
    /** The two-scan link (PairDeviceScreen). */
    onAddDevice: () -> Unit,
    onOpenMoreOptions: () -> Unit,
    viewModel: FipsMeshViewModel = hiltViewModel(),
    vaultsModel: DesktopVaultsViewModel = hiltViewModel(),
    copies: MeshSyncViewModel = hiltViewModel(),
) {
    val status by viewModel.status.collectAsState()
    val devices by viewModel.devices.collectAsState()
    val vaults by vaultsModel.vaults.collectAsState()
    val orderLine by vaultsModel.orderLine.collectAsState()
    val home by viewModel.homeVaultState.collectAsState()
    val sync by copies.sync.collectAsState()
    val progress by copies.progress.collectAsState()

    // The bridge never calls back, so "Connected" is re-read while this page is on top.
    LaunchedEffect(status.running) {
        while (status.running) {
            delay(2000)
            viewModel.refresh()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(DevicesRules.TITLE) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText, navigationIconContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            val entries = DevicesRules.entries(devices, vaults)
            val now = System.currentTimeMillis() / 1000
            // The Vaults' order sets their order in your public lists: arrows only when there are two or more.
            val ordered = entries.filter { it.vault != null }
            MeshSection(null) {
                if (entries.isEmpty()) {
                    Text(DevicesRules.NO_DEVICES, color = SecondaryText, fontSize = 15.sp, modifier = Modifier.padding(vertical = 14.dp))
                }
                entries.forEachIndexed { i, e ->
                    if (i > 0) MeshDivider()
                    val copy = e.meshNpub?.let { DevicesRules.copyState(it, sync, progress) }
                    val st = if (copy?.copying == true) DevicesRules.Status(copy.text, true) else DevicesRules.status(e.device, status.running, now)
                    val vi = ordered.indexOf(e)
                    DeviceRow(
                        entry = e,
                        status = st,
                        detail = DevicesRules.detail(
                            e.kind,
                            copiedAt = e.meshNpub?.let { sync.lastAt[it] },
                            waiting = if (e.kind == DevicesRules.Kind.SPARE_PHONE) home.waiting else null,
                            now = now,
                        ),
                        onUp = if (ordered.size > 1 && vi > 0) ({ vaultsModel.move(vi, vi - 1) }) else null,
                        onDown = if (ordered.size > 1 && vi in 0 until ordered.lastIndex) ({ vaultsModel.move(vi, vi + 1) }) else null,
                        onOpen = { e.device?.let { onOpenDevice(it.npub) } ?: e.vault?.let { onOpenVault(it.id) } },
                    )
                }
            }
            orderLine?.let { MeshFooter(it, WarningYellow) }
            AddButton(
                onClick = {
                    // Adding a device turns the link on first (Q2, DevicesDefaults); queued, so pairing's own start waits.
                    if (DevicesDefaults.LINK_SWITCH_IN_MORE_OPTIONS && !status.running && viewModel.isAvailable) viewModel.setEnabled(true)
                    onAddDevice()
                },
            )
            MeshFooter(DevicesRules.ADD_FOOTER)
            ThisPhoneSection(viewModel, status)
            NsiteHostSection()
            MeshSection(null) {
                MeshValueRow(DevicesRules.MORE_OPTIONS, "", chevron = true, onClick = onOpenMoreOptions)
            }
            Spacer(Modifier.height(24.dp))
        }
    }
}

/** One device: tile, name, kind and its one fact, and the dot. Opens the device's page. */
@Composable
private fun DeviceRow(
    entry: DevicesRules.Entry, status: DevicesRules.Status, detail: String,
    onUp: (() -> Unit)?, onDown: (() -> Unit)?, onOpen: () -> Unit,
) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().clickable(onClick = onOpen).padding(vertical = 12.dp)) {
        KindTile(entry.kind)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f)) {
            Text(entry.name, color = PrimaryText, fontSize = 16.sp, maxLines = 1)
            Text(detail, color = SecondaryText, fontSize = 13.sp, maxLines = 1)
            StatusDot(status.text, status.on)
        }
        if (onUp != null || onDown != null) {
            IconButton(onClick = { onUp?.invoke() }, enabled = onUp != null) {
                Icon(Icons.Filled.KeyboardArrowUp, contentDescription = "Move ${entry.name} up")
            }
            IconButton(onClick = { onDown?.invoke() }, enabled = onDown != null) {
                Icon(Icons.Filled.KeyboardArrowDown, contentDescription = "Move ${entry.name} down")
            }
        }
        Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(20.dp))
    }
}

@Composable
private fun AddButton(onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    Button(
        onClick = onClick,
        colors = ButtonDefaults.buttonColors(containerColor = colors.primary.copy(alpha = 0.25f), contentColor = colors.primary),
        modifier = Modifier.fillMaxWidth().padding(top = 20.dp),
    ) {
        Icon(Icons.Filled.QrCode2, contentDescription = null, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(6.dp))
        Text(DevicesRules.ADD)
    }
}
