package com.nostrvault.ui.screens.settings.listbackup

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.service.FollowListCopies
import com.nostrvault.service.ListBackupService
import com.nostrvault.service.ListHistory
import com.nostrvault.service.ListShrinkRule
import com.nostrvault.service.ListVersion
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * Restore one kept version of a list: shows what it brings back and takes out
 * ("Will follow again" / "Will unfollow", people by picture and name),
 * against the newest list fetched when this opens, and publishes only on the
 * tap. For the vault's versions and for follow lists from outside it ([FollowListCopies]); [from] says where such a
 * one came from. Twin of iOS `ListRestoreView`.
 */
@Composable
internal fun ListRestoreDialog(old: ListVersion, viewModel: ListBackupViewModel, from: String? = null, onClose: () -> Unit) {
    val name = ListShrinkRule.name(old.kind)
    var preview by remember(old.id) { mutableStateOf<ListBackupService.Preview?>(null) }
    var problem by remember(old.id) { mutableStateOf<String?>(null) }
    var working by remember(old.id) { mutableStateOf(false) }
    var done by remember(old.id) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val known by viewModel.profiles.collectAsState()
    val followed by viewModel.followed.collectAsState()
    val followedSet = remember(followed) { followed.toSet() }
    var refollowed by remember(old.id) { mutableStateOf(false) }
    var refollowProblem by remember(old.id) { mutableStateOf<String?>(null) }

    LaunchedEffect(preview) {
        val shown = preview ?: return@LaunchedEffect
        viewModel.fetchProfiles((shown.comeBack + shown.go).mapNotNull(ListVersionText::personKey).filter { it !in known }.take(300))
    }

    LaunchedEffect(old.id) {
        viewModel.preview(old)
            .onSuccess { preview = it }
            .onFailure { problem = it.message ?: "Your newest $name can't be checked. Nothing was changed." }
    }

    AlertDialog(
        onDismissRequest = { if (!working) onClose() },
        title = { Text("Restore $name") },
        text = {
            Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                Text(
                    if (from != null) "Your $name from ${ListBackupFormat.date(old.createdAt)}, $from: ${ListVersionText.count(old)}."
                    else "Your $name as ${ListVersionText.appInSentence(old.tags)} saved it on ${ListBackupFormat.date(old.createdAt)}: ${ListVersionText.count(old)}.",
                )
                Spacer(Modifier.size(10.dp))
                val shown = preview
                when {
                    done -> Text(FollowListCopies.restoredLine(shown?.current != null), color = Color(0xFF34C759))
                    problem != null -> Text(problem!!, color = Color(0xFFFF9500))
                    shown == null -> Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(8.dp))
                        Text("Checking your newest $name…", color = SecondaryText)
                    }
                    else -> {
                        shown.newerElsewhere?.let {
                            Text(FollowListCopies.newerLine(it, ListVersionText.count(it), ListBackupFormat.date(it.createdAt)), color = Color(0xFFFF9500))
                            Spacer(Modifier.size(8.dp))
                        }
                        val replaces = ListVersionText.replaces(shown.current?.let(ListVersion::of), old, ListBackupFormat::date)
                        if (shown.changesSomething && replaces != null) {
                            Text(replaces)
                            Spacer(Modifier.size(8.dp))
                        }
                        val note = refollowProblem ?: if (refollowed) "To restore the whole list instead, close this and open it again." else null
                        if (note != null) {
                            Text(note, color = if (refollowProblem != null) Color(0xFFFF9500) else SecondaryText)
                            Spacer(Modifier.size(8.dp))
                        }
                        Changes(ListVersionText.willAdd(old.kind), shown.comeBack, known, viewModel::fetchProfiles) { person ->
                            if (old.kind == 3) Refollow(following = person in followedSet, enabled = !working) {
                                refollowProblem = viewModel.refollow(old, person)
                                if (refollowProblem == null) refollowed = true
                            }
                        }
                        Changes(ListVersionText.willRemove(old.kind), shown.go, known, viewModel::fetchProfiles)
                        if (shown.replacesPrivate) {
                            Text(
                                "Your private items go back to the ones from ${ListBackupFormat.date(old.createdAt)}. " +
                                    "Private items added since then are removed.",
                                color = Color(0xFFFF9500),
                            )
                            Spacer(Modifier.size(8.dp))
                        }
                        if (shown.comeBack.isEmpty() && shown.go.isEmpty()) {
                            Text(if (shown.replacesPrivate) "Same public items as your newest $name." else "Same items as your newest $name.", color = SecondaryText)
                        }
                    }
                }
            }
        },
        confirmButton = {
            if (!done) {
                TextButton(
                    enabled = preview.let { it != null && (from == null || it.changesSomething) } && problem == null && !working && !refollowed,
                    onClick = {
                        val shown = preview ?: return@TextButton
                        working = true
                        scope.launch {
                            val message = viewModel.restore(old, shown)
                            working = false
                            if (message == null) done = true else problem = message
                        }
                    },
                ) { Text(if (working) "Restoring…" else "Restore") }
            }
        },
        dismissButton = {
            TextButton(enabled = !working, onClick = onClose) { Text(if (done) "Done" else "Cancel") }
        },
    )
}

@Composable
private fun Changes(
    title: String,
    items: Set<String>,
    known: Map<String, FeedProfile>,
    fetch: (List<String>) -> Unit,
    action: @Composable (person: String) -> Unit = {},
) {
    if (items.isEmpty()) return
    var shown by remember(items) { mutableIntStateOf(50) }
    Text("$title (${items.size})", fontWeight = FontWeight.SemiBold, fontSize = 14.sp)
    // People first, those with a known name before the rest, then by name.
    val sorted = items.sortedWith(compareBy<String>({ ListVersionText.personKey(it) == null }, { ListVersionText.personKey(it)?.let { pk -> pk !in known } ?: false }, { key ->
        ListVersionText.personKey(key)?.let { personName(it, known).lowercase() } ?: key
    }))
    val visible = sorted.take(shown)
    LaunchedEffect(shown) { if (shown > 50) fetch(visible.mapNotNull(ListVersionText::personKey).filter { it !in known }) }
    visible.forEach { key ->
        val person = ListVersionText.personKey(key)
        Row(verticalAlignment = Alignment.CenterVertically) {
            ListEntryLabel(person = person, text = ListHistory.label(key), known = known, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.weight(1f).padding(vertical = 2.dp))
            if (person != null) action(person)
        }
    }
    if (items.size > shown) TextButton(onClick = { shown += 100 }) { Text("Show ${minOf(100, items.size - shown)} more", fontSize = 12.sp) }
    Spacer(Modifier.size(8.dp))
}

/** Follow one person again without restoring the list; a checkmark once followed. */
@Composable
private fun Refollow(following: Boolean, enabled: Boolean, onClick: () -> Unit) {
    if (following) Icon(NostrVaultIcons.CheckCircle, contentDescription = "Following", tint = Color(0xFF34C759), modifier = Modifier.size(20.dp))
    else TextButton(enabled = enabled, onClick = onClick) { Text("Re-follow", fontSize = 12.sp) }
}
