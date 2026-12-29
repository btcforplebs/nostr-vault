package com.nostrvault.ui.screens.settings.listbackup

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.FollowListCopies
import com.nostrvault.service.FollowListScan
import com.nostrvault.service.ListBackupService
import com.nostrvault.service.ListHistory
import com.nostrvault.service.ListShrinkRule
import com.nostrvault.service.ListVersion
import com.nostrvault.service.ListVersionMerge
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText

/**
 * Every kept version of one list, newest first: the app that saved it, when,
 * how many entries and what it changed against the one before, the wipes
 * flagged. Tap an older one to restore it, or the explained Merge entry on
 * top to bring back entries from several ([ListMergeScreen], mergeable lists
 * only). The follows also have the copies saved on this phone and Scan
 * Relays ([followCopiesSections]). Twin of iOS `ListVersionsView`.
 */
@Composable
internal fun ListVersionsPage(key: ListHistory.Key, viewModel: ListBackupViewModel, onBack: () -> Unit) {
    val groups by viewModel.groups.collectAsState()
    val versions = groups[key].orEmpty()
    val state by viewModel.state.collectAsState()
    val account by viewModel.account.collectAsState()
    val isFollows = key == FollowListCopies.key
    val copies by viewModel.copies.collectAsState()
    val scan by viewModel.scan.collectAsState()
    // A version and, when it isn't one of the vault's, where it came from. An account switch closes both.
    var restoring by remember(account) { mutableStateOf<Pair<ListVersion, String?>?>(null) }
    var merging by remember(account) { mutableStateOf(false) }
    if (merging) {
        BackHandler { merging = false }
        ListMergeScreen(key = key, viewModel = viewModel, onBack = { merging = false })
        return
    }

    ListBackupScaffold(title = ListBackupFormat.title(key), onBack = onBack) { padding ->
        LazyColumn(
            contentPadding = PaddingValues(
                top = padding.calculateTopPadding() + 8.dp,
                bottom = padding.calculateBottomPadding() + 16.dp,
                start = 16.dp,
                end = 16.dp,
            ),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item {
                val mergeable = ListVersionMerge.mergeKind(key.kind) != null && key.d.isEmpty() && versions.isNotEmpty()
                ListVersionsChoice(kind = key.kind, onMerge = if (mergeable) ({ merging = true }) else null)
            }
            if (versions.isEmpty()) item { NoVersions(state, onRetry = viewModel::load) }
            itemsIndexed(versions, key = { _, v -> v.id }) { index, version ->
                val older = versions.getOrNull(index + 1)
                val wiped = older != null && ListShrinkRule.shrank(older, version)
                ListRow(onClick = if (index > 0) ({ restoring = version to null }) else null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(ListVersionText.title(version), color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f, fill = false))
                                if (index == 0) { Spacer(Modifier.width(6.dp)); Text("Now", color = SecondaryText, fontSize = 12.sp) }
                            }
                            Text(ListVersionText.detail(version, older), color = SecondaryText, fontSize = 13.sp)
                            if (wiped) Text(ListVersionText.WIPED, color = Color(0xFFFF9500), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        }
                        if (index > 0) Text("Restore", color = Color(0xFF0A84FF), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            item {
                Text(
                    "Restoring signs the old version again as a new list. Your vault keeps the one it replaces.",
                    color = SecondaryText,
                    fontSize = 12.sp,
                )
            }
            if (isFollows) {
                followCopiesSections(
                    copies = copies.filter { it.pubkey == account },
                    scan = if (scan.pubkey == account) scan else FollowListScan(),
                    held = versions.mapTo(HashSet()) { it.id },
                    onScan = viewModel::scanRelays,
                    onDelete = viewModel::deleteCopy,
                    onRestore = { version, from -> restoring = version to from },
                )
            }
        }
    }
    restoring?.let { (old, from) -> ListRestoreDialog(old = old, viewModel = viewModel, from = from, onClose = { restoring = null }) }
}

/** In place of the versions when there are none to show. */
@Composable
private fun NoVersions(state: ListBackupService.State, onRetry: () -> Unit) = when (state) {
    ListBackupService.State.UNAVAILABLE -> Column {
        Text("Your vault didn't answer. Make sure it is running, then try again.", color = SecondaryText)
        TextButton(onClick = onRetry) { Text("Try again") }
    }
    ListBackupService.State.EXTERNAL -> Text(ListVersionText.EXTERNAL_RELAY, color = SecondaryText)
    ListBackupService.State.LOADED -> Text("Your vault has no versions of this list yet.", color = SecondaryText)
    else -> ReadingVault()
}
