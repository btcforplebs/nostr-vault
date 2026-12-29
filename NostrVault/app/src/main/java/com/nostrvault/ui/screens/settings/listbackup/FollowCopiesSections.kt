package com.nostrvault.ui.screens.settings.listbackup

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FollowingSnapshotStore
import com.nostrvault.service.FollowListCopies
import com.nostrvault.service.FollowListScan
import com.nostrvault.service.ListVersion
import com.nostrvault.ui.screens.settings.InfoButton
import com.nostrvault.ui.screens.settings.SettingsHelp
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * On the follows page of List backups, under the vault's own versions: the [copies] this phone saved, and Scan Relays.
 * Either can hold a list the vault never had. A tap opens the same Restore as a vault version, with where it came from.
 * [held]: the ids the vault keeps, shown above already. Twin of iOS `FollowCopiesSections`.
 */
internal fun LazyListScope.followCopiesSections(
    copies: List<ListVersion>,
    scan: FollowListScan,
    held: Set<String>,
    onScan: () -> Unit,
    onDelete: (ListVersion) -> Unit,
    onRestore: (ListVersion, String) -> Unit,
) {
    item { SectionTitle("Saved on this device", SettingsHelp.ACCOUNT_FOLLOWING_BACKUP) }
    if (copies.isEmpty()) item { Note("No copies saved on this device yet.") }
    itemsIndexed(copies, key = { _, copy -> copy.id }) { index, copy ->
        CopyRow(ListBackupFormat.date(copy.createdAt), copy, copies.getOrNull(index + 1), onDelete = { onDelete(copy) }) {
            onRestore(copy, "saved on this device")
        }
    }
    item { Note("A copy is saved each time your follow list changes. The last ${FollowingSnapshotStore.MAX_SNAPSHOTS} are kept.") }

    item { SectionTitle("On your relays") }
    val new = scan.found.filter { it.id !in held }
    items(new, key = { "scan-${it.id}" }) { version ->
        CopyRow(ListVersionText.title(version), version, older = null) { onRestore(version, "found on your relays") }
    }
    if (scan.running) item { Note("Asking ${scan.asked} ${if (scan.asked == 1) "relay" else "relays"}…") }
    if (scan.finished) item { Note(FollowListCopies.scanSummary(scan.found.size, scan.found.size - new.size, scan.answered, scan.asked)) }
    item {
        Button(onClick = onScan, enabled = !scan.running, modifier = Modifier.fillMaxWidth()) {
            Text(if (scan.finished) "Rescan Relays" else "Scan Relays")
        }
    }
    item { Note("Looks for older follow lists your relays still have.") }
}

@Composable
private fun CopyRow(title: String, version: ListVersion, older: ListVersion?, onDelete: (() -> Unit)? = null, onRestore: () -> Unit) {
    ListRow(onClick = onRestore) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, color = PrimaryText, fontSize = 15.sp)
                Text(ListVersionText.detail(version, older), color = SecondaryText, fontSize = 13.sp)
            }
            Text("Restore", color = Color(0xFF0A84FF), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            if (onDelete != null) IconButton(onClick = onDelete, modifier = Modifier.padding(start = 6.dp).size(32.dp)) {
                Icon(NostrVaultIcons.Delete, contentDescription = "Delete copy", tint = SecondaryText, modifier = Modifier.size(18.dp))
            }
        }
    }
}

@Composable
private fun SectionTitle(title: String, help: SettingsHelp? = null) =
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 12.dp)) {
        Text(title, color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        if (help != null) InfoButton(help)
    }

@Composable
private fun Note(text: String) = Text(text, color = SecondaryText, fontSize = 13.sp)
