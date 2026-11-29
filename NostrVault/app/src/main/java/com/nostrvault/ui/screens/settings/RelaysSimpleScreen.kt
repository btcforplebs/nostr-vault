package com.nostrvault.ui.screens.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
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
import com.nostrvault.relay.RelayStatusLine
import com.nostrvault.service.RelayStatusRecorder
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
    /** Tapping a row (not its switch): that relay's page, [RelayStatusScreen]. */
    onOpenRelay: (url: String) -> Unit = {},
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
    val results by viewModel.results.collectAsState()
    val statuses by RelayStatusRecorder.statuses.collectAsState()
    val byKey = remember(statuses) { RelayStatusLine.byMatrixKey(statuses.values) }
    fun lineFor(row: RelayDraft.Row, on: Boolean) =
        RelayStatusLine.line(byKey[row.entry.key], results[row.entry.key].asLine(), on)
    // "N of M relays online": every relay switched on in Your relays or Messages, once each.
    val summary = rows.filter { RelaysSimple.isPublicOn(it) || it.has(Job.DMS) }
        .associate { it.entry.key to lineFor(it, true).online }
        .let(RelayStatusLine::summary)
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
            summary?.let { (text, dot) ->
                item {
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
                        RelayDot(dot, 10.dp)
                        Text(text, color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 10.dp))
                    }
                }
            }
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
                val on = RelaysSimple.isPublicOn(row)
                SwitchRow(row, on, lineFor(row, on), accent, { onOpenRelay(row.entry.url) }) { viewModel.setPublic(row.entry.key, it) }
            }
            item { Note("Your posts go here, and people reach you here. Other apps find you through this list.") }

            item { Header("Messages") }
            items(rows, key = { "m" + it.entry.key }) { row ->
                val on = row.has(Job.DMS)
                SwitchRow(row, on, lineFor(row, on), accent, { onOpenRelay(row.entry.url) }) { viewModel.set(row.entry.key, Job.DMS, it) }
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

/** A relay row: dot, host, tags and status line; the row opens the relay's page, the switch only switches. */
@Composable
private fun SwitchRow(
    row: RelayDraft.Row,
    on: Boolean,
    line: RelayStatusLine.Line,
    accent: Color,
    onOpen: () -> Unit,
    onSet: (Boolean) -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(onClick = onOpen).padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
    ) {
        RelayDot(line.dot)
        // Name, tags and line share the space left of the switch, so every switch lines up.
        Column(Modifier.weight(1f).padding(start = 10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    RelayMatrix.label(row.entry.url), color = PrimaryText, fontSize = 15.sp, maxLines = 1,
                    overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false),
                )
                if (RelayMatrix.isRecommended(row.entry.url)) RecommendedTag(accent)
                if (line.signedIn) SignedInTag()
            }
            Text(
                line.text, color = if (line.dot == RelayStatusLine.Dot.RED) ErrorRed else SecondaryText,
                fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        Spacer(Modifier.width(8.dp))
        Switch(
            checked = on, onCheckedChange = onSet,
            colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = accent),
        )
        Icon(NostrVaultIcons.Navigate, contentDescription = "Open ${RelayMatrix.label(row.entry.url)}", tint = SecondaryText,
            modifier = Modifier.padding(start = 4.dp).size(20.dp))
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
