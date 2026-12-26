package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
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
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupJoin
import com.nostrvault.data.model.groups.GroupLink
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * "Join a group" (groups rebuild D3): paste an `naddr` (kind 39000), a NIP-29
 * `host'group-id`, or a relay address with the group id beside it, plus an
 * invite code if the group gave one. The group is added only once its relay
 * has let us in; a refusal shows the relay's own words.
 * Apple twin: Views/Groups/GroupJoinSheet.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupJoinSheet(
    /** A link that opened this screen (nostrvault://group?ref=…), typed in for you. */
    initial: String? = null,
    /** The invite code from the same link. */
    initialCode: String? = null,
    onJoined: (GroupRef) -> Unit,
    onCancel: () -> Unit,
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    // A whole shared invite (several lines) or a link comes in as its group and code.
    val opened = initial?.let(GroupLink::parseInvite)
    var address by rememberSaveable { mutableStateOf(opened?.ref ?: initial.orEmpty()) }
    var groupId by rememberSaveable { mutableStateOf("") }
    var code by rememberSaveable { mutableStateOf(initialCode ?: opened?.code.orEmpty()) }
    var joining by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    /** The group just asked: it is among the requests in Messages until an admin answers. */
    var requested by remember { mutableStateOf<GroupRef?>(null) }
    val scope = rememberCoroutineScope()
    val a = address.trim()
    // A relay address was typed (not an naddr or host'id): the id goes in its own field.
    val needsId = a.lowercase().let { it.startsWith("wss://") || it.startsWith("ws://") }
    val parsed: GroupRef.Parsed? = when {
        a.isEmpty() -> null
        needsId -> if (groupId.isBlank()) null else GroupRef.make(a, groupId, viewModel.allowLoopback)
        else -> GroupRef.parse(a, viewModel.allowLoopback)
    }
    val ref = parsed?.refOrNull()
    val canJoin = ref != null && viewModel.canSign && !joining && requested != ref

    fun join() {
        val target = ref ?: return
        joining = true
        failure = null
        requested = null
        scope.launch {
            when (val result = viewModel.groups.sending.join(target, code)) {
                GroupJoin.State.Joined -> onJoined(target)
                is GroupJoin.State.Failed -> failure = result.reason
                // Asked, and an admin decides: say so, or the person asks again.
                GroupJoin.State.Requested -> requested = target
                else -> Unit
            }
            joining = false
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Join a group", fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = { TextButton(onClick = onCancel) { Text("Cancel", color = PrimaryText) } },
                actions = {
                    if (joining) CircularProgressIndicator(Modifier.size(22.dp).padding(end = 4.dp), strokeWidth = 2.dp)
                    else TextButton(onClick = ::join, enabled = canJoin) {
                        Text("Join", color = if (canJoin) LocalNostrVaultColors.current.primary else SecondaryText, fontWeight = FontWeight.SemiBold)
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(16.dp),
        ) {
            Field(address, { typed ->
                failure = null
                // A pasted invite or link: keep just its group, and its code if the code field is empty.
                val invite = GroupLink.parseInvite(typed)?.takeIf { typed.trim() != it.ref }
                address = invite?.ref ?: typed
                invite?.code?.let { if (code.isBlank()) code = it }
            }, "Invite, link, naddr1…, host'group-id or wss://relay", enabled = !joining, single = false)
            if (needsId) Field(groupId, { groupId = it; failure = null }, "Group id", enabled = !joining)
            Field(code, { code = it }, "Invite code (if you have one)", enabled = !joining)
            val hint = when (parsed) {
                is GroupRef.Parsed.Refused -> explain(parsed.error) to ErrorRed
                is GroupRef.Parsed.Ok -> "Group ${parsed.ref.groupId} on ${parsed.ref.host}" to SecondaryText
                null -> "Groups (NIP-29) live on their own relay. Ask the group for its link or address." to SecondaryText
            }
            Text(hint.first, color = hint.second, fontSize = 13.sp, modifier = Modifier.padding(top = 4.dp, start = 4.dp))
            if (requested != null && requested == ref) {
                Spacer(Modifier.size(16.dp))
                Text("Requested · waiting for an admin", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    "The group shows up in your list once an admin lets you in. No need to ask again.",
                    color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 4.dp),
                )
            }
            failure?.let {
                Spacer(Modifier.size(16.dp))
                Text("Not joined", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                Row(verticalAlignment = Alignment.Top, modifier = Modifier.padding(top = 4.dp)) {
                    Icon(NostrVaultIcons.Alert, null, tint = ErrorRed, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.size(6.dp))
                    Text(it, color = ErrorRed, fontSize = 14.sp)
                }
            }
            if (!viewModel.canSign) {
                Spacer(Modifier.size(16.dp))
                Text(GroupSending.READ_ONLY, color = SecondaryText, fontSize = 14.sp)
            }
        }
    }
}

@Composable
private fun Field(value: String, onChange: (String) -> Unit, label: String, enabled: Boolean, single: Boolean = true) {
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        placeholder = { Text(label, color = SecondaryText) },
        singleLine = single,
        maxLines = if (single) 1 else 4,
        enabled = enabled,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
        colors = OutlinedTextFieldDefaults.colors(focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText),
        modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp),
    )
}

/** What a refused reference means, in words. */
internal fun explain(error: GroupRef.ParseError): String = when (error) {
    GroupRef.ParseError.NOT_A_GROUP -> "That isn't a group link or address."
    GroupRef.ParseError.NO_RELAY -> "That link doesn't say which relay the group is on."
    GroupRef.ParseError.BAD_RELAY -> "That relay address doesn't look right."
    GroupRef.ParseError.INSECURE_RELAY -> "Group relays must use wss:// (encrypted)."
    GroupRef.ParseError.MESH_RELAY -> "Groups can't use a .fips or mesh address."
    GroupRef.ParseError.LOOPBACK_RELAY -> "That address points at this device or your local network."
    GroupRef.ParseError.BAD_ID -> "Group ids use letters, numbers, - and _."
}
