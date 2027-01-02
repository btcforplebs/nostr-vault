package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupAdmin
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WarningYellow
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * "Create a group" (Messages › Groups): a relay (gang by default), then name,
 * about, photo and invite only. Create sends the 9007 and, once the relay takes
 * it, the full 9002 (GroupAdmin.create). A relay that won't let you make groups
 * says why here, in its own words. Apple twin: Views/Groups/GroupCreateView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupCreateScreen(
    onCreated: (GroupRef) -> Unit,
    onCancel: () -> Unit,
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    var relay by rememberSaveable { mutableStateOf(GroupAdminFrames.DEFAULT_RELAY) }
    var details by remember { mutableStateOf(GroupAdminFrames.Details("", "", "", closed = false)) }
    var creating by remember { mutableStateOf(false) }
    var uploading by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    /** The relay asked for a sign-in and the signer app is being asked (bunker or Amber). */
    var askingSigner by remember { mutableStateOf(false) }
    var photoError by remember { mutableStateOf<String?>(null) }
    /** Made, but the details didn't save: say so before opening it. */
    var madeWithWarning by remember { mutableStateOf<Pair<GroupRef, String>?>(null) }
    val scope = rememberCoroutineScope()
    val relayOk = GroupRef.make(relay, "x", viewModel.allowLoopback) is GroupRef.Parsed.Ok
    val busy = creating || uploading || madeWithWarning != null
    val canCreate = viewModel.canSign && relayOk && details.name.isNotBlank() && !busy

    fun create() {
        creating = true
        failure = null
        askingSigner = false
        scope.launch {
            val result = viewModel.groups.admin.create(relay.trim(), details, onAskingSigner = { askingSigner = true })
            askingSigner = false
            when (result) {
                is GroupAdmin.Created.Ok ->
                    if (result.warning == null) onCreated(result.ref) else madeWithWarning = result.ref to result.warning
                is GroupAdmin.Created.Failed -> failure = result.reason
            }
            creating = false
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Create a group", fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = { TextButton(onClick = onCancel) { Text("Cancel", color = PrimaryText) } },
                actions = {
                    if (creating) CircularProgressIndicator(Modifier.size(22.dp).padding(end = 4.dp), strokeWidth = 2.dp)
                    else TextButton(onClick = ::create, enabled = canCreate) {
                        Text("Create", color = if (canCreate) LocalNostrVaultColors.current.primary else SecondaryText, fontWeight = FontWeight.SemiBold)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(16.dp)) {
            Text("Relay", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp))
            FormField(relay, { relay = it; failure = null }, "wss://relay", enabled = !busy, single = true)
            Text(
                if (relayOk) "The group lives on this relay. It must let you make groups."
                else "Group relays use wss:// (encrypted).",
                color = if (relayOk) SecondaryText else ErrorRed, fontSize = 13.sp,
                modifier = Modifier.padding(start = 4.dp, bottom = 12.dp),
            )
            GroupDetailsForm(
                details = details,
                onEdit = { edit -> details = edit(details); failure = null },
                enabled = !busy,
                blossom = viewModel.blossomService,
                uploading = uploading,
                onUploading = { uploading = it },
                onError = { photoError = it },
            )
            photoError?.let { Text(it, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp)) }
            if (askingSigner) {
                Spacer(Modifier.size(16.dp))
                Text(GroupAdmin.ASKING_SIGNER, color = PrimaryText, fontSize = 14.sp)
            }
            failure?.let { Problem("Not created", it, ErrorRed) }
            madeWithWarning?.let { (ref, why) ->
                Problem("Group made, but its details didn't save", why, WarningYellow)
                Text(
                    "Open the group", color = LocalNostrVaultColors.current.primary, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 12.dp).clickable { onCreated(ref) }.padding(vertical = 4.dp),
                )
            }
            if (!viewModel.canSign) {
                Spacer(Modifier.size(16.dp))
                Text(GroupSending.READ_ONLY, color = SecondaryText, fontSize = 14.sp)
            }
        }
    }
}

@Composable
private fun Problem(title: String, text: String, tint: androidx.compose.ui.graphics.Color) {
    Spacer(Modifier.size(16.dp))
    Text(title, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    Row(verticalAlignment = Alignment.Top, modifier = Modifier.padding(top = 4.dp)) {
        Icon(NostrVaultIcons.Alert, null, tint = tint, modifier = Modifier.size(16.dp))
        Spacer(Modifier.size(6.dp))
        Text(text, color = if (tint == ErrorRed) ErrorRed else PrimaryText, fontSize = 14.sp)
    }
}
