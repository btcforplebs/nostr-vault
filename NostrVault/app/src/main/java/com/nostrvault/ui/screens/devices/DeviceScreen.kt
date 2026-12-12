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
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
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
import com.nostrvault.ui.screens.dashboard.DesktopVaultStatusCard
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsViewModel
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground

/**
 * One device's page (devices flow §2.3), the same layout for every kind: name, kind and status, Copying, Waiting to
 * send, What it's doing, Its web address, Show it in your public lists, one Remove, and its ID. Parts show only when
 * they apply. Replaces the Mesh device page and the Desktop Vault page (a computer was removed on both). Opened by
 * device ID, or by desktop Vault id for a computer reached only at a web address. Apple twin: `DevicePage.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DeviceScreen(
    npub: String?,
    vaultId: String?,
    onBack: () -> Unit,
    viewModel: FipsMeshViewModel = hiltViewModel(),
    vaultsModel: DesktopVaultsViewModel = hiltViewModel(),
) {
    val devices by viewModel.devices.collectAsState()
    val vaults by vaultsModel.vaults.collectAsState()
    val status by viewModel.status.collectAsState()
    val device = npub?.let { n -> devices.firstOrNull { it.npub == n } }
    val vault = vaults.firstOrNull { v -> (vaultId != null && v.id == vaultId) || (npub != null && v.meshNpub == npub) }
    val entry = if (device == null && vault == null) null else DevicesRules.Entry(device, vault)
    LaunchedEffect(Unit) { vaultsModel.load() }

    // Leaving once: Remove goes back itself, so the "it is gone" effect below must not pop a second page.
    var leaving by remember { mutableStateOf(false) }
    val leave = { if (!leaving) { leaving = true; onBack() } }
    // Gone (removed elsewhere): back to the list, once the list this page goes by has arrived. The Vaults fill from
    // config at once but the devices start empty, so a page opened by device ID waits for the devices (Tron low 2).
    LaunchedEffect(entry == null) {
        val arrived = if (npub != null) devices.isNotEmpty() else vaults.isNotEmpty()
        if (entry == null && arrived) leave()
    }

    // The name, kept however the page is left (back arrow, system back); Remove leaves nothing to keep.
    val key = npub ?: vaultId.orEmpty()
    var name by rememberSaveable(key) { mutableStateOf(entry?.name.orEmpty()) }
    var nameLoaded by rememberSaveable(key) { mutableStateOf(entry != null) }
    // Only a name the person typed is saved: the page shows the device's name over the Vault's, so saving what it
    // merely showed would rename one after the other on Back (Tron low 1).
    var edited by rememberSaveable(key) { mutableStateOf(false) }
    LaunchedEffect(entry != null) { if (entry != null && !nameLoaded) { name = entry.name; nameLoaded = true } }
    val latestName by rememberUpdatedState(name)
    val latestLoaded by rememberUpdatedState(nameLoaded)
    val latestEdited by rememberUpdatedState(edited)
    DisposableEffect(key) {
        onDispose {
            if (!latestLoaded || !latestEdited) return@onDispose
            val typed = latestName.trim()
            npub?.let { n ->
                val saved = viewModel.devices.value.firstOrNull { it.npub == n }
                if (saved != null && typed != saved.name) viewModel.updateDevice(n) { it.copy(name = typed) }
            }
            // One name: a computer's Vault takes the same one.
            vaultsModel.vaults.value.firstOrNull { v -> (vaultId != null && v.id == vaultId) || (npub != null && v.meshNpub == npub) }
                ?.let { v -> if (typed.isNotEmpty()) vaultsModel.rename(v.id, typed) }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(entry?.name ?: "Device", maxLines = 1) },
                navigationIcon = { IconButton(onClick = { leave() }) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText, navigationIconContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        val e = entry ?: return@Scaffold
        val now = System.currentTimeMillis() / 1000
        Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
            MeshSection(null) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
                    KindTile(e.kind)
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(e.name, color = PrimaryText, fontSize = 16.sp, maxLines = 1)
                        Text(e.kind.label, color = SecondaryText, fontSize = 13.sp)
                    }
                    val st = DevicesRules.status(e.device, status.running, now)
                    StatusDot(st.text, st.on)
                }
                MeshDivider()
                Text(e.kind.blurb, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(vertical = 12.dp))
            }
            OutlinedTextField(
                value = name, onValueChange = { name = it; nameLoaded = true; edited = true }, singleLine = true, label = { Text("Name") },
                modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
            )

            DeviceCopySection(e, vaults)
            if (e.kind == DevicesRules.Kind.SPARE_PHONE) DeviceSendSection(viewModel)
            e.meshNpub?.let { n ->
                if (e.kind == DevicesRules.Kind.COMPUTER || e.kind == DevicesRules.Kind.HOME_BOX) {
                    DesktopVaultStatusCard(onlyFor = n, title = DevicesRules.WHAT_ITS_DOING)
                }
            }
            e.vault?.let { DeviceWebAddressSection(it, vaultsModel) }
            when {
                e.vault != null -> DesktopVaultListedSection(e.vault, vaultsModel)
                e.device != null && e.kind != DevicesRules.Kind.PHONE && e.kind != DevicesRules.Kind.BROWSER -> DevicePhotoStorage(e.device.npub)
            }
            DeviceRemoveSection(e, viewModel, vaultsModel, onRemoved = { leave() })
            e.meshNpub?.let { DeviceIdSection(it) }
            Spacer(Modifier.height(24.dp))
        }
    }
}

/** The device ID at the bottom, small, with Copy (today's "Mesh Address"). */
@Composable
private fun DeviceIdSection(npub: String) {
    val clipboard = LocalClipboardManager.current
    val colors = LocalNostrVaultColors.current
    MeshSection(DevicesRules.DEVICE_ID) {
        Text(npub, color = SecondaryText, fontSize = 12.sp, fontFamily = FontFamily.Monospace, lineHeight = 16.sp, modifier = Modifier.padding(vertical = 12.dp))
        MeshDivider()
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().clickable { clipboard.setText(AnnotatedString(npub)) }.padding(vertical = 14.dp)) {
            Icon(NostrVaultIcons.Copy, contentDescription = null, tint = colors.primary, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(12.dp))
            Text(DevicesRules.COPY_ID, color = colors.primaryText, fontSize = 16.sp)
        }
    }
}
