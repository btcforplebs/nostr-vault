package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.DesktopVaultsRules
import com.nostrvault.relay.MacSync
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.ui.screens.settings.HavenRelaySettingsViewModel
import com.nostrvault.ui.screens.settings.MeshSyncViewModel
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsViewModel
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow

// The parts of a device's page (devices flow §2.3) that run something: Copying, Waiting to send, Remove.

/**
 * Copying: this phone's catch-up with the device ("Up to date · copied 5 min ago") and, on the first computer (the
 * one the relay copies its full history from), that copy's line. One Copy now runs whichever applies; it is the old
 * Sync now on Your Devices and Sync with your vaults, so it does nothing new.
 */
@Composable
internal fun DeviceCopySection(
    e: DevicesRules.Entry,
    vaults: List<DesktopVault>,
    copies: MeshSyncViewModel = hiltViewModel(),
    mac: HavenRelaySettingsViewModel = hiltViewModel(),
) {
    val sync by copies.sync.collectAsState()
    val progress by copies.progress.collectAsState()
    val macSync by mac.macSync.collectAsState()
    val checkRequested by mac.checkRequested.collectAsState()
    val pollNow by mac.pollNow.collectAsState()
    val relayReady by RelayForegroundService.readyForConnections.collectAsState()
    LaunchedEffect(Unit) { mac.pollMacSync() }

    val computer = e.kind == DevicesRules.Kind.COMPUTER || e.kind == DevicesRules.Kind.HOME_BOX
    val now = System.currentTimeMillis() / 1000
    val meshLine = e.meshNpub?.let { DevicesRules.copyLine(it, sync, progress, now) }
    val configuredMac = mac.configuredMac
    val first = e.vault != null && computer && configuredMac.isNotEmpty() &&
        DesktopVaultsRules.ordered(vaults).firstOrNull()?.id == e.vault.id
    if (meshLine == null && !first && !(computer && e.meshNpub != null)) return

    val meshEnabled = e.meshNpub != null && copies.setupDone && sync.running == null && sync.queued.isEmpty()
    val macView = MacSync.view(macSync, configuredMac, checkRequested, pollNow)
    val macEnabled = first && YourDevicesRules.desktopSyncEnabled(configuredMac, macView.running, checkRequested, relayReady)
    val colors = LocalNostrVaultColors.current
    val failed = e.meshNpub?.let { DevicesRules.copyState(it, sync, progress)?.failed } == true

    MeshSection("Copying", footer = COPY_FOOTER) {
        if (e.meshNpub != null) {
            Text(meshLine ?: "Not copied yet", color = if (failed) WarningYellow else PrimaryText, fontSize = 15.sp,
                modifier = Modifier.padding(top = 12.dp, bottom = if (first) 4.dp else 0.dp))
        }
        if (first) {
            Text(macView.headline, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.padding(top = 12.dp))
            macView.detail?.let { Text(it, color = SecondaryText, fontSize = 13.sp, lineHeight = 18.sp) }
        }
        Button(
            onClick = {
                if (meshEnabled) copies.syncNow()
                if (macEnabled) mac.checkSyncWithMac()
            },
            enabled = meshEnabled || macEnabled,
            shape = RoundedCornerShape(10.dp),
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
            modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
        ) { Text(DevicesRules.COPY_NOW) }
    }
}

internal const val COPY_FOOTER = "Your devices copy on their own every 15 minutes while Nostr Vault is open. Copy now does it right away."

/** Waiting to send: what waits for the spare phone, and Send now (the mobile vault queue's drain, as before). */
@Composable
internal fun DeviceSendSection(viewModel: FipsMeshViewModel) {
    val home by viewModel.homeVaultState.collectAsState()
    val colors = LocalNostrVaultColors.current
    MeshSection("Waiting to send", footer = PHOTOS_ROUTE_LINE) {
        Text(
            DevicesRules.sendLine(home.waiting, home.publicPending, home.lastSentAt) + (home.lastProblem?.let { " ($it)" } ?: ""),
            color = PrimaryText, fontSize = 15.sp, modifier = Modifier.padding(top = 12.dp),
        )
        Button(
            onClick = viewModel::sendHomeVaultNow,
            enabled = YourDevicesRules.mobileSendEnabled(home),
            shape = RoundedCornerShape(10.dp),
            colors = ButtonDefaults.buttonColors(containerColor = colors.primary),
            modifier = Modifier.fillMaxWidth().padding(vertical = 10.dp),
        ) { Text(DevicesRules.SEND_NOW) }
    }
}

/**
 * Remove this device: one Remove for every kind. A computer with a desktop Vault asks once whether to take it out of
 * your public lists too (the old Delete this Vault), then leaves both lists; a computer used to need two removes.
 */
@Composable
internal fun DeviceRemoveSection(e: DevicesRules.Entry, viewModel: FipsMeshViewModel, vaults: DesktopVaultsViewModel, onRemoved: () -> Unit) {
    var ask by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    var line by remember { mutableStateOf<String?>(null) }
    val removeDevice = { e.device?.let { viewModel.removeDevice(it.npub) }; onRemoved() }
    val afterVault = { why: String? ->
        working = false
        if (why == null) removeDevice() else line = why
    }
    MeshSection(null, footer = line ?: DevicesRules.removeFooter(e.kind)) {
        Text(
            if (working) "Taking it out of your lists…" else DevicesRules.REMOVE,
            color = if (working) SecondaryText else ErrorRed, fontSize = 16.sp,
            modifier = Modifier.fillMaxWidth().clickable(enabled = !working) { ask = true }.padding(vertical = 14.dp),
        )
    }
    if (!ask) return
    val vault = e.vault
    if (vault == null) {
        AlertDialog(
            onDismissRequest = { ask = false },
            title = { Text("Remove ${e.name}?") },
            confirmButton = { TextButton(onClick = { ask = false; removeDevice() }) { Text("Remove", color = ErrorRed) } },
            dismissButton = { TextButton(onClick = { ask = false }) { Text("Cancel") } },
        )
    } else {
        AlertDialog(
            onDismissRequest = { ask = false },
            title = { Text("Remove ${e.name}?") },
            text = { Text("Also take it out of your public lists? Yes removes its addresses from your relays, message inbox and photo storage. No leaves them there as ordinary entries.") },
            confirmButton = {
                Column {
                    TextButton(onClick = { ask = false; working = true; line = null; vaults.delete(vault, unlist = true, afterVault) }) { Text("Yes, take it out") }
                    TextButton(onClick = { ask = false; line = null; vaults.delete(vault, unlist = false, afterVault) }) { Text("No, leave my lists as they are") }
                    TextButton(onClick = { ask = false }) { Text("Cancel") }
                }
            },
        )
    }
}
