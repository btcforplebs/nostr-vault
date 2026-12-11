package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.DesktopVault
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultText
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultsViewModel
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow

/**
 * A computer's "Its web address" (devices flow §2.3), from the old Desktop Vault page's "How it's reached": the
 * optional https address, locked while a public list names it, and its last copy over that address. Same rules and
 * edits as before ([DesktopVaultsViewModel.setAddress], [DesktopVaultsViewModel.addressLockedLine]).
 */
@Composable
internal fun DeviceWebAddressSection(vault: DesktopVault, viewModel: DesktopVaultsViewModel) {
    val lists by viewModel.lists.collectAsState()
    val loading by viewModel.loading.collectAsState()
    var address by remember(vault.id, vault.httpsURL) { mutableStateOf(vault.httpsURL.orEmpty()) }
    var addressLine by remember { mutableStateOf<String?>(null) }
    // Read with the lists, so it follows them as they load.
    val locked = remember(lists, loading, vault) { viewModel.addressLockedLine(vault) }
    val lastCopy by produceState<String?>(null, vault.httpsURL) { value = viewModel.statusLine(vault) }

    MeshSection(DevicesRules.WEB_ADDRESS, footer = if (addressLine == null) locked ?: webNote(vault) else null) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 8.dp)) {
            OutlinedTextField(
                value = address, onValueChange = { address = it; addressLine = null }, enabled = locked == null, singleLine = true,
                placeholder = { Text("https://vault.example.com") }, textStyle = TextStyle(fontFamily = FontFamily.Monospace),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                modifier = Modifier.weight(1f),
            )
            if (address != vault.httpsURL.orEmpty() && locked == null) {
                TextButton(onClick = { addressLine = viewModel.setAddress(vault.id, address) }) { Text("Save") }
            }
        }
        lastCopy?.let {
            MeshDivider()
            Text(it, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.fillMaxWidth().padding(vertical = 12.dp))
        }
    }
    if (addressLine != null) MeshFooter(addressLine!!, WarningYellow)
}

/** What each way of reaching it carries (the old §2.2 rule 1 notes, without "Mesh"). */
internal fun webNote(vault: DesktopVault): String = when {
    vault.meshNpub == null -> DesktopVaultText.WEB_ONLY_NOTE
    vault.httpsURL == null -> "Optional. Add one if it is also on the web; your posts and photos can then reach it from anywhere."
    else -> "It's reached directly first and at this address when it can't be. Drafts and private files only go directly."
}
