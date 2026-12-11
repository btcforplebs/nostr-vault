package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.DMInbox
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.relay.RelayStatusBook
import com.nostrvault.relay.RelayStatusLine
import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.RelayStatusRecorder
import com.nostrvault.ui.theme.*
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * One relay's page, opened by tapping a row on Settings → Relays (Relays page
 * plan D-O10, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3): Status, Sign-in,
 * Use it for and a Log of what this app run saw, then Remove from all lists and Block this relay (one-page plan §2,
 * RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md).
 * Shares [viewModel] with [RelaysSimpleScreen], so job switches wait for its
 * Save. The log is memory only ([RelayStatusRecorder]) and never sent anywhere.
 * "Sign in now" shows on one of your own relays that asked to sign in when
 * the app won't sign by itself (a bunker or Amber account, or a sign-in the
 * signer didn't sign): a tap signs in once ([RelayAuthResponder.signInNow]).
 * Twin of web's RelayStatusPage.jsx (#2807).
 * The Apple twin is `Views/Settings/RelayStatusPage.swift` (A-O10).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RelayStatusScreen(
    url: String,
    onBack: () -> Unit,
    viewModel: RelayMatrixViewModel,
) {
    val accent = LocalNostrVaultColors.current.primary
    val state by viewModel.draft.collectAsState()
    val results by viewModel.results.collectAsState()
    val statuses by RelayStatusRecorder.statuses.collectAsState()
    val key = RelayMatrix.key(url)
    val status = remember(statuses, key) { RelayStatusLine.byMatrixKey(statuses.values)[key] }
    val probe = results[key]
    val line = RelayStatusLine.line(status, probe.asLine())
    val row = remember(state, key) { state?.let { com.nostrvault.relay.RelayDraft.rows(it) }?.firstOrNull { it.entry.key == key && !it.removed } }
    val clipboard = LocalClipboardManager.current
    val clock = remember { SimpleDateFormat("HH:mm", Locale.getDefault()) }
    val log = RelayStatusLine.logLines(status) { clock.format(Date(it)) }
    // Re-read with the book: a sign-in the signer declined turns the button on.
    val signInNow = remember(statuses, key) { RelayStatusLine.showsSignInNow(status, RelayAuthResponder.canSignInNow(url)) }
    var signInNowNote by remember(key) { mutableStateOf<String?>(null) }
    LaunchedEffect(status?.signIn) { if (status?.signIn != RelayStatusBook.SignIn.ASKED) signInNowNote = null }

    LaunchedEffect(key) { if (probe == null) viewModel.probe(listOf(url)) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(RelayMatrix.label(url), fontWeight = FontWeight.Bold, maxLines = 1) },
                navigationIcon = { IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, contentDescription = "Back") } },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = WindowBackground,
                    titleContentColor = PrimaryText,
                    navigationIconContentColor = PrimaryText,
                ),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                    RelayDot(line.dot, 10.dp)
                    SelectionContainer(Modifier.padding(start = 10.dp).weight(1f, fill = false)) {
                        Text(url, color = PrimaryText, fontSize = 15.sp)
                    }
                    if (RelayMatrix.isRecommended(url)) RecommendedTag(accent)
                    if (line.signedIn) SignedInTag()
                }
            }

            item { PageHeader("Status") }
            item { ValueRow("Status", if (line.online) "Online" else if (line.dot == RelayStatusLine.Dot.YELLOW) "Connecting" else "Not answering") }
            item {
                val speed = when (probe) {
                    is RelayProbeResult.Answered -> "${probe.milliseconds} ms"
                    is RelayProbeResult.Unreachable -> "Not answering"
                    RelayProbeResult.Probing -> "Checking…"
                    null -> status?.speedMs?.let { "$it ms" } ?: "–"
                }
                ValueRow(RelaysPageModel.Page.SPEED, speed)
            }
            item {
                val since = status?.connectedSinceMs
                when {
                    since != null -> ValueRow("Connected since", clock.format(Date(since)))
                    status?.lastError != null -> ValueRow("Last error", status.lastError)
                    probe is RelayProbeResult.Unreachable -> ValueRow("Last error", probe.why)
                }
            }

            item { PageHeader("Sign-in") }
            item { ValueRow("Sign-in", RelayStatusLine.signInText(status)) }
            if (signInNow) {
                item {
                    Button(
                        onClick = { signInNowNote = RelayStatusLine.signInNowResult(RelayAuthResponder.signInNow(url)) },
                        colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                    ) { Text(RelayStatusLine.SIGN_IN_NOW) }
                }
                signInNowNote?.let { note -> item { Footer(note) } }
            }
            item { Footer("Some relays, often paid ones, ask you to prove who you are before they let you read or post.") }

            // Use it for (plan §2): the three lists for a relay others can reach; Look-ups, Search and Import for one
            // used only on this device.
            val deviceOnly = row?.entry?.section == com.nostrvault.relay.RelayDraft.Section.DEFAULTS ||
                (row == null && !com.nostrvault.relay.RelayDraft.listable(DMInbox.normalizedRelayURL(url)))
            val switches = if (deviceOnly) {
                listOf(Job.READ to RelaysPageModel.Advanced.LOOKUPS, Job.SEARCH to RelaysPageModel.Advanced.SEARCH, Job.IMPORT to RelaysPageModel.Advanced.IMPORT)
            } else {
                listOf(Job.WRITE to RelaysPageModel.Page.POSTS, Job.READ to RelaysPageModel.Page.READ, Job.DMS to RelaysPageModel.Page.MESSAGES)
            }
            item { PageHeader(RelaysPageModel.Page.USE_FOR) }
            items(switches, key = { "job" + it.first.name }) { (job, label) ->
                JobRow(label, row?.has(job) == true, accent, enabled = state != null) { on ->
                    if (row != null) viewModel.set(key, job, on) else if (on) viewModel.add(url, setOf(job))
                }
            }
            item { Footer(if (deviceOnly) RelaysPageModel.Page.DEVICE_FOOTER + " " + RelaysPageModel.Page.USE_FOR_FOOTER else RelaysPageModel.Page.USE_FOR_FOOTER) }

            item { PageHeader("Log") }
            if (log.isEmpty()) {
                item { Footer("Nothing yet in this app run.") }
            } else {
                items(log.size, key = { "log$it" }) { i ->
                    Text(log[i], color = PrimaryText, fontSize = 12.sp, fontFamily = FontFamily.Monospace,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp))
                }
            }
            item {
                Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        enabled = log.isNotEmpty(),
                        onClick = { clipboard.setText(AnnotatedString(url + "\n" + log.joinToString("\n"))) },
                    ) { Text("Copy log", color = accent) }
                    OutlinedButton(
                        enabled = probe != RelayProbeResult.Probing,
                        onClick = { viewModel.recheck(url) },
                    ) { Text("Check now", color = accent) }
                }
            }
            item { Footer("Kept on this device for this app run only. Never sent anywhere.") }

            if (row != null) {
                item { Spacer(Modifier.height(12.dp)) }
                if (listOf(Job.WRITE, Job.READ, Job.DMS).any(row::has) || deviceOnly) {
                    item {
                        TextButton(
                            onClick = { if (deviceOnly) viewModel.remove(key) else viewModel.removeFromAll(key); onBack() },
                            modifier = Modifier.fillMaxWidth(),
                        ) { Text(RelaysPageModel.Page.REMOVE, color = ErrorRed, fontSize = 16.sp) }
                    }
                }
                if (RelayMatrix.isPublicRelay(DMInbox.normalizedRelayURL(url))) {
                    item {
                        Column(Modifier.fillMaxWidth().clickable { viewModel.block(url); onBack() }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                            Text(RelaysPageModel.Page.BLOCK, color = ErrorRed, fontSize = 15.sp)
                            Text(RelaysPageModel.Page.BLOCK_FOOTER, color = SecondaryText, fontSize = 12.sp)
                        }
                    }
                }
                item { Spacer(Modifier.height(32.dp)) }
            }
        }
    }
}

internal fun RelayProbeResult?.asLine(): RelayStatusLine.Probe? = when (this) {
    null -> null
    is RelayProbeResult.Answered -> RelayStatusLine.Probe(ms = milliseconds)
    is RelayProbeResult.Unreachable -> RelayStatusLine.Probe(why = why)
    RelayProbeResult.Probing -> RelayStatusLine.Probe(checking = true)
}

internal fun RelayStatusLine.Dot.color(): Color = when (this) {
    RelayStatusLine.Dot.GREEN -> SuccessGreen
    RelayStatusLine.Dot.YELLOW -> SlowAmber
    RelayStatusLine.Dot.RED -> ErrorRed
    RelayStatusLine.Dot.GREY -> TertiaryText
}

@Composable
internal fun RelayDot(dot: RelayStatusLine.Dot, size: androidx.compose.ui.unit.Dp = 8.dp) {
    Box(Modifier.size(size).background(dot.color(), CircleShape))
}

@Composable
internal fun RecommendedTag(accent: Color) {
    Text(
        "Recommended", color = accent, fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1,
        modifier = Modifier.padding(start = 8.dp)
            .background(accent.copy(alpha = 0.15f), RoundedCornerShape(3.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
    )
}

/** The sign-in badge: the relay asked and took the sign-in. */
@Composable
internal fun SignedInTag() {
    Text(
        "Signed in", color = SuccessGreen, fontSize = 10.sp, fontWeight = FontWeight.Bold, maxLines = 1,
        modifier = Modifier.padding(start = 6.dp)
            .background(SuccessGreen.copy(alpha = 0.15f), RoundedCornerShape(3.dp)).padding(horizontal = 5.dp, vertical = 1.dp),
    )
}

@Composable
private fun PageHeader(title: String) {
    Text(
        title.uppercase(), color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 1.sp,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 4.dp),
    )
}

@Composable
private fun ValueRow(title: String, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(title, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Text(value, color = SecondaryText, fontSize = 14.sp, maxLines = 2, modifier = Modifier.padding(start = 12.dp))
    }
}

@Composable
private fun Footer(text: String) {
    Text(text, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
}

@Composable
private fun JobRow(label: String, on: Boolean, accent: Color, enabled: Boolean, onSet: (Boolean) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Text(label, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Switch(
            checked = on, onCheckedChange = onSet, enabled = enabled,
            colors = SwitchDefaults.colors(checkedThumbColor = OnAccent, checkedTrackColor = accent),
        )
    }
}
