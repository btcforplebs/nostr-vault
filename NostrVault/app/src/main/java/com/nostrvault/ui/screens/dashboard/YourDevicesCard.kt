package com.nostrvault.ui.screens.dashboard

import com.nostrvault.ui.screens.devices.DevicesRules
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.fips.FipsMeshManager
import com.nostrvault.fips.MeshReach
import com.nostrvault.fips.MyDevice
import com.nostrvault.fips.MyDevicesRules
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.SuccessGreen
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

/**
 * Vault Dashboard › Your devices: your linked devices with the green dot for the connected ones. For now the card is
 * a link to the one Your devices page (devices flow §2.1; the Devices tile waits on the dashboard redesign): every row
 * and the "Your devices" row open it, and Add a device lives there. Twin of iOS `YourDevicesSection.swift`.
 */
@Composable
internal fun YourDevicesCard(
    onOpenDevices: () -> Unit,
    viewModel: YourDevicesViewModel = hiltViewModel(),
) {
    val devices by viewModel.devices.collectAsState()
    // In reach changes as the mesh meets them: re-read while the card is up.
    LaunchedEffect(Unit) {
        while (true) {
            viewModel.refresh()
            delay(REFRESH_MS)
        }
    }
    DashSection(
        title = "Your devices",
        detail = DashboardDeviceWords.meshCount(devices),
    ) {
        val titles = DashboardDeviceWords.titles(devices)
        devices.forEachIndexed { i, device ->
            if (i > 0) DashDivider()
            DeviceRow(device, titles[device.npub] ?: device.title, onClick = onOpenDevices)
        }
        if (devices.isNotEmpty()) DashDivider()
        SettingLink(Icons.Filled.Devices, if (devices.isEmpty()) "Add your other devices" else "Your devices", null, onClick = onOpenDevices)
    }
}

@Composable
private fun DeviceRow(device: MyDevice, title: String, onClick: () -> Unit) {
    val reach = if (device.reached) DevicesRules.CONNECTED else DevicesRules.NOT_CONNECTED
    val kind = DevicesRules.kind(device.role, null).label
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { contentDescription = "$title, $kind, $reach" }
            .padding(horizontal = 14.dp, vertical = 11.dp),
    ) {
        Box(Modifier.size(26.dp), contentAlignment = Alignment.Center) {
            Box(Modifier.size(10.dp).background(if (device.reached) SuccessGreen else SecondaryText.copy(alpha = 0.5f), CircleShape))
        }
        Column(Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(kind, color = SecondaryText, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

private const val REFRESH_MS = 5_000L

@HiltViewModel
class YourDevicesViewModel @Inject constructor(
    private val mesh: FipsMeshManager,
    configStore: ConfigStore,
) : ViewModel() {
    val devices = combine(configStore.config, mesh.status) { cfg, st ->
        MeshReach.devices(cfg, st)
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    suspend fun refresh() = mesh.refresh()
}
