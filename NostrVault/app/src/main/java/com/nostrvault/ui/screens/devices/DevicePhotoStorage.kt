package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.fips.MediaServerVaults
import com.nostrvault.service.NostrService
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

/**
 * A spare phone's (or a linked computer that is not a desktop Vault) "Photo storage" on its page (devices flow §2.3):
 * whether your media server list names it. Read only: that list changes only with Media Servers' Save (Logen
 * 2026-10-31, 2026-11-08; ServerListPublishOnlyOnSaveTest), so the Add / Take off stays there.
 */
@HiltViewModel
class DevicePhotoStorageViewModel @Inject constructor(
    configStore: ConfigStore,
    nostr: NostrService,
) : ViewModel() {
    /** Listed now, by device ID, as the stored choice and the newest published list leave it. */
    val listed: StateFlow<Set<String>> = combine(configStore.config, nostr.serverLists) { cfg, lists ->
        MediaServerVaults.rows(cfg, lists[nostr.ownerHexPubkey].orEmpty()).filter { it.listed }.map { it.npub }.toSet()
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptySet())

    init {
        nostr.ownerHexPubkey.takeIf { it.isNotEmpty() }?.let { nostr.fetchServerList(it) }
    }
}

@Composable
internal fun DevicePhotoStorage(npub: String, viewModel: DevicePhotoStorageViewModel = hiltViewModel()) {
    val listed by viewModel.listed.collectAsState()
    MeshSection(DevicesRules.PUBLIC_LISTS, footer = PHOTO_STORAGE_NOTE) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
            Column(Modifier.weight(1f)) {
                Text(DevicesRules.PHOTO_STORAGE, color = PrimaryText, fontSize = 16.sp)
                Text(DevicesRules.PHOTO_STORAGE_DETAIL, color = SecondaryText, fontSize = 13.sp)
            }
            Text(if (npub in listed) "On" else "Off", color = SecondaryText, fontSize = 15.sp)
        }
    }
}

internal const val PHOTO_STORAGE_NOTE = "This list is public. Change it in Settings › Media Servers, where Save publishes it."
