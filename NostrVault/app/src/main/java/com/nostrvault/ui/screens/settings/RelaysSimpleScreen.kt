package com.nostrvault.ui.screens.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.relay.RelaysSimple
import com.nostrvault.ui.theme.*

/**
 * Settings → Relays, simple view (outbox plan §2, words approved by Logen
 * 2026-11-29): "Your relays" with one switch each (My posts + Mentions),
 * "Messages" (the DM inbox), Add, Use recommended relays, and Advanced for
 * the full grid ([RelayMatrixScreen]), which shares this [viewModel] and its
 * unsaved edits. The Apple twin is `Views/Settings/RelaysSimpleView.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RelaysSimpleScreen(
    onBack: () -> Unit,
    onOpenAdvanced: () -> Unit,
    /** After Save; true when it published a relay list (kind 10002). */
    onSaved: (publishedRelayList: Boolean) -> Unit = {},
    viewModel: RelayMatrixViewModel = hiltViewModel(),
) {
    val cfg by viewModel.config.collectAsState()
    val state by viewModel.draft.collectAsState()
    val checking by viewModel.checking.collectAsState()
    val accent = LocalNostrVaultColors.current.primary
    val changes = state?.let(RelayDraft::changeCount) ?: 0
    val rows = remember(state) { state?.let(RelaysSimple::rows).orEmpty() }
    val problems = state?.let { RelayMatrix.problems(RelaysSimple.publishedLists(it), cfg.ownHavenDMInboxURL, emptyList()) }.orEmpty()

    var adding by remember { mutableStateOf(false) }
    var resetting by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }

    BackHandler(enabled = changes > 0) { leaving = true }
    val back = { if (changes > 0) leaving = true else onBack() }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Relays", fontWeight = FontWeight.Bold) },
                navigationIcon = { IconButton(onClick = back) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        bottomBar = { if (state != null && !checking) RelaySaveBar(changes, accent) { confirming = true } },
        containerColor = WindowBackground,
    ) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item {
                Note("Relays carry your posts and messages. Nostr Vault picks good ones for you.", PrimaryText, 14.sp)
            }
            if (state == null) {
                item { Note("Loading your relay lists…") }
                return@LazyColumn
            }
            if (checking) item { Note("Checking your published lists…") }
            items(problems, key = { "p" + it.title }) { problem ->
                Row(verticalAlignment = Alignment.Top, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
                    Text("!", color = if (problem.broken) ErrorRed else SlowAmber, fontWeight = FontWeight.Bold,
                        fontSize = 16.sp, modifier = Modifier.width(18.dp))
                    Text("${problem.title} ${problem.detail}", color = PrimaryText, fontSize = 14.sp)
                }
            }

            item { Header("Your relays") }
            items(rows, key = { "y" + it.entry.key }) { row ->
                SwitchRow(row, RelaysSimple.isPublicOn(row), accent) { viewModel.setPublic(row.entry.key, it) }
            }
            item { Note("Your posts go here, and people reach you here. Other apps find you through this list.") }

            item { Header("Messages") }
            items(rows, key = { "m" + it.entry.key }) { row ->
                SwitchRow(row, row.has(Job.DMS), accent) { viewModel.set(row.entry.key, Job.DMS, it) }
            }
            item { Note("Where private messages arrive. Two is safer than one.") }

            item {
                Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = { adding = true }, modifier = Modifier.fillMaxWidth()) {
                        Text("Add a relay", color = accent)
                    }
                    OutlinedButton(onClick = { resetting = true }, modifier = Modifier.fillMaxWidth()) {
                        Text("Use recommended relays", color = accent)
                    }
                }
            }
            item {
                Text(
                    "Advanced", color = accent, fontSize = 15.sp,
                    modifier = Modifier.fillMaxWidth().clickable(onClick = onOpenAdvanced)
                        .padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
                )
            }
        }
    }

    if (adding) AddRelayDialog(onAdd = { viewModel.add(it, RelaysSimple.PUBLIC_JOBS) }, onDismiss = { adding = false })

    if (resetting) {
        AlertDialog(
            onDismissRequest = { resetting = false },
            text = { Text("Replace your relays with the recommended set? Relays you added are turned off, not deleted.") },
            confirmButton = {
                TextButton(onClick = { viewModel.useRecommended(); resetting = false }) { Text("Use recommended relays", color = accent) }
            },
            dismissButton = { TextButton(onClick = { resetting = false }) { Text("Cancel") } },
        )
    }

    val plan = if (confirming) viewModel.plan() else null
    if (plan != null) {
        RelaySaveSheet(
            plan = plan,
            changes = changes,
            accent = accent,
            onSave = {
                viewModel.save()
                confirming = false
                onSaved(plan.relayListTags != null)
            },
            onDismiss = { confirming = false },
        )
    }

    if (leaving) {
        AlertDialog(
            onDismissRequest = { leaving = false },
            title = { Text("Discard ${changes.changesLabel()}?") },
            text = { Text("Nothing has been saved or published.") },
            confirmButton = { TextButton(onClick = { leaving = false; onBack() }) { Text("Discard", color = ErrorRed) } },
            dismissButton = { TextButton(onClick = { leaving = false }) { Text("Keep editing") } },
        )
    }
}

@Composable
private fun AddRelayDialog(onAdd: (String) -> Unit, onDismiss: () -> Unit) {
    var typed by remember { mutableStateOf("") }
    var refused by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Add a relay") },
        text = {
            Column {
                OutlinedTextField(
                    value = typed, onValueChange = { typed = it; refused = false },
                    placeholder = { Text("relay.example.com") }, singleLine = true,
                )
                if (refused) {
                    Text(
                        "This address can't go on your public list. Add it under Advanced → This device only.",
                        color = ErrorRed, fontSize = 12.sp, modifier = Modifier.padding(top = 8.dp),
                    )
                }
            }
        },
        confirmButton = {
            TextButton(enabled = RelayMatrix.relayURL(typed) != null, onClick = {
                when (val added = RelaysSimple.parse(typed)) {
                    is RelaysSimple.Added.Ok -> { onAdd(added.url); onDismiss() }
                    RelaysSimple.Added.NotPublic -> refused = true
                    RelaysSimple.Added.Invalid -> Unit
                }
            }) { Text("Add") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
private fun SwitchRow(row: RelayDraft.Row, on: Boolean, accent: Color, onSet: (Boolean) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
    ) {
        // Name and badge share the space left of the switch, so every switch lines up.
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.weight(1f)) {
            Text(
                RelayMatrix.label(row.entry.url), color = PrimaryText, fontSize = 15.sp, maxLines = 1,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
            )
            if (RelayMatrix.isRecommended(row.entry.url)) {
                Text(
                    "Recommended", color = accent, fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1,
                    modifier = Modifier.padding(start = 8.dp)
                        .background(accent.copy(alpha = 0.15f), RoundedCornerShape(3.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
                )
            }
        }
        Spacer(Modifier.width(8.dp))
        Switch(
            checked = on, onCheckedChange = onSet,
            colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = accent),
        )
    }
}

@Composable
private fun Header(title: String) {
    Text(
        title.uppercase(), color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp),
    )
}

@Composable
private fun Note(text: String, color: Color = SecondaryText, size: androidx.compose.ui.unit.TextUnit = 12.sp) {
    Text(text, color = color, fontSize = size, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
}
