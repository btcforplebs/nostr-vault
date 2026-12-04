package com.nostrvault.ui.screens.groups

import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupAdminFrames
import com.nostrvault.data.model.groups.GroupInfo
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * Group info's admin tools, shown only to someone in the relay-signed 39001:
 * Edit group (9002), Invite only (9002, closed), Make an invite code (9009) and
 * share it, Delete group (9008, after a confirm). Remove member and delete
 * message sit on their rows. Every action shows the relay's answer.
 * Apple twin: Views/Groups/GroupAdminSection.swift.
 */
@Composable
internal fun GroupAdminSection(
    ref: GroupRef,
    name: String,
    info: GroupInfo?,
    viewModel: GroupsViewModel,
    onEdit: () -> Unit,
    onDeleted: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val accent = LocalNostrVaultColors.current.primary
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var code by remember { mutableStateOf<String?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }

    fun act(what: String, block: suspend () -> String?) {
        busy = what
        error = null
        scope.launch {
            error = block()
            busy = null
        }
    }

    Text("Admin", color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 4.dp, top = 20.dp, bottom = 6.dp))
    Column(Modifier.fillMaxWidth().background(SecondaryGroupedBg, RoundedCornerShape(12.dp)).padding(horizontal = 16.dp, vertical = 6.dp)) {
        Text(
            "Edit name, about and photo", color = accent, fontSize = 15.sp,
            modifier = Modifier.fillMaxWidth().clickable(enabled = busy == null && info != null, onClick = onEdit).padding(vertical = 10.dp),
        )
        HorizontalDivider()
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 4.dp)) {
            Column(Modifier.weight(1f)) {
                Text("Invite only", color = PrimaryText, fontSize = 15.sp)
                Text(
                    if (info?.isClosed == true) "People join with an invite code, or an admin adds them." else "Anyone with the link can join.",
                    color = SecondaryText, fontSize = 13.sp,
                )
            }
            if (busy == "closed") CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
            else Switch(
                checked = info?.isClosed == true,
                enabled = busy == null && info != null,
                onCheckedChange = { on -> act("closed") { viewModel.groups.admin.setClosed(ref, on) } },
            )
        }
        // Codes only mean something on an invite-only group (pyramid refuses 9009 on an open one).
        if (info?.isClosed == true) {
            HorizontalDivider()
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                Text(
                    "Make an invite code", color = accent, fontSize = 15.sp,
                    modifier = Modifier.weight(1f).clickable(enabled = busy == null) {
                        act("invite") {
                            viewModel.groups.admin.invite(ref).fold(onSuccess = { code = it; null }, onFailure = { it.message })
                        }
                    }.padding(vertical = 10.dp),
                )
                if (busy == "invite") CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
            }
            code?.let { c ->
                SelectionContainer { Text(c, color = PrimaryText, fontSize = 20.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold) }
                Text(
                    "Share invite", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, com.nostrvault.data.model.groups.GroupLink.shareText(name, ref, viewModel.groups.relayKey(ref.relayUrl), c))
                        }
                        context.startActivity(Intent.createChooser(send, "Share invite"))
                    }.padding(vertical = 10.dp),
                )
            }
        }
        HorizontalDivider()
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
            Text(
                "Delete group", color = ErrorRed, fontSize = 15.sp,
                modifier = Modifier.weight(1f).clickable(enabled = busy == null) { confirmDelete = true }.padding(vertical = 10.dp),
            )
            if (busy == "delete") CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
        }
        error?.let { Text(it, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(bottom = 8.dp)) }
    }

    if (confirmDelete) {
        GroupDeleteGroupDialog(
            name = name,
            onConfirm = {
                confirmDelete = false
                busy = "delete"
                error = null
                scope.launch {
                    val why = viewModel.groups.admin.deleteGroup(ref)
                    busy = null
                    if (why == null) onDeleted() else error = why
                }
            },
            onDismiss = { confirmDelete = false },
        )
    }
}
