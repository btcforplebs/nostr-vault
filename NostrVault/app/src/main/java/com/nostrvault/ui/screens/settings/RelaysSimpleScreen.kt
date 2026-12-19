package com.nostrvault.ui.screens.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayDraft
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.relay.RelayMatrix.Job
import com.nostrvault.relay.RelayStatusLine
import com.nostrvault.relay.RelaysSimple
import com.nostrvault.relay.desktopVaultsInEffect
import com.nostrvault.service.RelayStatusRecorder
import com.nostrvault.ui.screens.settings.RelaysPageModel.RelayList
import com.nostrvault.ui.screens.settings.RelaysPageModel.Words
import com.nostrvault.ui.screens.settings.desktopvaults.DesktopVaultEntryRows
import com.nostrvault.ui.screens.settings.desktopvaults.desktopVaultEntries
import com.nostrvault.ui.theme.*

/**
 * Settings → Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md, Logen go 2026-12-11): the
 * health line, the intro, three lists (Where your posts go / Where you read: the relay list, kind 10002; Where your
 * messages arrive: the DM inbox, kind 10050), Your Vault, Recommended, and a link to Advanced
 * ([RelaysAdvancedScreen]). One draft ([viewModel]) holds all three lists, shared with the relay page and Advanced;
 * one Save bar publishes them after one confirm. Twin of web `RelaysPage.jsx` (#3508) and Apple `RelaysSimpleView.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RelaysSimpleScreen(
    onBack: () -> Unit,
    onOpenAdvanced: () -> Unit,
    /** Tapping a row: that relay's page, [RelayStatusScreen]. */
    onOpenRelay: (url: String) -> Unit = {},
    /** Where you read's footer link: Feed settings' "Also look on public relays". */
    onOpenFeedSettings: () -> Unit = {},
    onOpenVault: (String) -> Unit = {},
    /** After Save; true when it published a relay list (kind 10002). */
    onSaved: (publishedRelayList: Boolean) -> Unit = {},
    viewModel: RelayMatrixViewModel = hiltViewModel(),
) {
    val cfg by viewModel.config.collectAsState()
    val state by viewModel.draft.collectAsState()
    val checking by viewModel.checking.collectAsState()
    val results by viewModel.results.collectAsState()
    val follow by viewModel.follow.collectAsState()
    val report by viewModel.saveReport.collectAsState()
    val repair by viewModel.repairOffered.collectAsState()
    val statuses by RelayStatusRecorder.statuses.collectAsState()
    val relayStatus by RelayForegroundService.relayStatus.collectAsState()
    val accent = LocalNostrVaultColors.current.primary
    val online = rememberOnline()

    val byKey = remember(statuses) { RelayStatusLine.byMatrixKey(statuses.values) }
    fun lineFor(url: String) = RelayStatusLine.line(byKey[RelayMatrix.key(url)], results[RelayMatrix.key(url)].asLine())
    val changes = state?.let(RelayDraft::changeCount) ?: 0
    val problem = state?.let(RelaysPageModel::saveProblem)

    // The health line reads the lists as last published or saved, never the draft.
    val health = RelaysPageModel.health(
        online = online,
        checking = checking,
        unchecked = state?.let(RelaysPageModel::unchecked) ?: false,
        saved = state?.let(RelaysPageModel::saved),
        statuses = state?.let(RelaysPageModel::listed).orEmpty().map { url ->
            val line = lineFor(url)
            when {
                line.online -> true
                line.dot == RelayStatusLine.Dot.RED -> false
                else -> null
            }
        },
    )
    val locked = state == null || checking

    var adding by remember { mutableStateOf<RelayList?>(null) }
    var addedPrivate by remember { mutableStateOf(false) }
    var confirming by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    var fixing by remember { mutableStateOf<Triple<RelaysPageModel.Fix, RelayDraft.State, List<String>>?>(null) }
    var fixError by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(checking) {
        if (checking) return@LaunchedEffect
        viewModel.refreshSuggestions()
        viewModel.probe(RelayMatrix.wellKnownRelays.filterNot { RelayBlocklist.isBlocked(it) })
    }

    BackHandler(enabled = changes > 0) { leaving = true }
    val back = { if (changes > 0) leaving = true else onBack() }

    val checkAgain = { state?.let { viewModel.checkAgain(RelaysPageModel.listed(it)) }; Unit }
    val askFix = { fix: RelaysPageModel.Fix ->
        val current = state
        if (current != null) {
            val (next, added) = RelaysPageModel.addRecommended(current, fix)
            // Already in the unsaved draft: the health line reads saved lists, so Save is what fixes it (Tron #3515 L2).
            if (added.isEmpty() && changes > 0) {
                if (problem == null) confirming = true else fixError = problem
            }
            // The recommended relays are already saved: ask them again.
            else if (added.isEmpty()) checkAgain()
            else {
                // The fix publishes the whole draft, so it keeps Save's rules (Tron #3508 3).
                val why = RelaysPageModel.fixProblem(next, RelayDraft.plan(next, ownRelay = "", ownInbox = ""))
                fixError = why
                if (why == null) fixing = Triple(fix, next, added)
            }
        }
    }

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
        bottomBar = {
            if (state != null && !checking && changes > 0) {
                Column(Modifier.fillMaxWidth().background(Surface1).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Button(
                        onClick = { confirming = true }, enabled = problem == null,
                        colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(Words.save(changes), fontWeight = FontWeight.SemiBold) }
                    if (problem != null) Text(problem, color = ErrorRed, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp))
                }
            }
        },
        containerColor = WindowBackground,
    ) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            item(key = "health") { RelaysHealthLine(health, accent, fixLocked = locked, onFix = askFix, onCheck = checkAgain) }
            item(key = "intro") { RelaysNote(Words.INTRO, PrimaryText, 14.sp) }
            fixError?.let { item(key = "fixError") { RelaysNote(it, ErrorRed) } }
            if (addedPrivate) item(key = "private") { RelaysNote(Words.ADD_PRIVATE, SlowAmber) }
            items(report, key = { "r$it" }) { RelaysNote(it, if (" not saved: " in it) ErrorRed else SecondaryText) }
            if (repair && !locked) item(key = "usePublished") { RelaysLinkRow(Words.USE_PUBLISHED, Words.USE_PUBLISHED_SUB, viewModel::usePublished) }
            val s = state
            if (s == null) {
                item { RelaysNote(RelaysPageModel.Health.CHECKING) }
                return@LazyColumn
            }
            // The thin-list warnings stay, under their own list (same words); the empty ones are the health line's.
            val thin = RelayMatrix.problems(RelaysSimple.publishedLists(s), cfg.ownHavenDMInboxURL, emptyList())
            fun warn(p: RelayMatrix.Problem) = thin.firstOrNull { it == p }?.let { "${it.title} ${it.detail}" }
            val warnings = mapOf(
                RelayList.POSTS to warn(RelayMatrix.Problem.ManyWrite),
                RelayList.READ to warn(RelayMatrix.Problem.OneRead),
                RelayList.MESSAGES to warn(RelayMatrix.Problem.OneDM),
            )
            RelayList.entries.forEach { list ->
                relayListSection(
                    list = list,
                    entries = RelaysPageModel.entries(s, list),
                    lineFor = ::lineFor,
                    accent = accent,
                    locked = locked,
                    fixLocked = locked,
                    warning = warnings[list],
                    onOpen = onOpenRelay,
                    onRemove = { key -> viewModel.set(key, list.job, false) },
                    onUndo = { key -> viewModel.undo(key, list) },
                    onAdd = { adding = list },
                    onFix = askFix,
                    onOpenFeedSettings = onOpenFeedSettings.takeIf { list == RelayList.READ },
                )
            }

            item(key = "vaultH") { RelaysSectionHeader(Words.VAULT) }
            item(key = "vault") { RelaysVaultRow(RelayCardStatus.of(relayStatus, cfg.useExternalRelay)) }
            item(key = "vaultD") {
                DesktopVaultEntryRows(
                    desktopVaultEntries(s.published.vaultRelays, s.published.vaultInboxes, vaults = cfg.desktopVaultsInEffect),
                    onOpenVault, Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
                )
            }
            item(key = "vaultF") { RelaysNote(Words.VAULT_FOOTER) }

            recommended(s, follow, results, cfg.blockedRelays, accent, locked, viewModel)

            item(key = "adv") { Spacer(Modifier.height(12.dp)); RelaysLinkRow(Words.ADVANCED, Words.ADVANCED_SUB, onOpenAdvanced) }
            item(key = "end") { Spacer(Modifier.height(32.dp)) }
        }
    }

    adding?.let { list ->
        AddRelayToListDialog(list, onAdd = { typed ->
            when (typed) {
                is RelaysPageModel.Typed.Public -> { viewModel.add(typed.url, setOf(list.job)); addedPrivate = false }
                // Only this network reaches it: we put it under Advanced for them, and say so.
                is RelaysPageModel.Typed.DeviceOnly -> { viewModel.add(typed.url, setOf(list.job)); addedPrivate = true }
                RelaysPageModel.Typed.Invalid -> Unit
            }
        }, onDismiss = { adding = null })
    }

    fixing?.let { (fix, next, added) ->
        // A list found nowhere goes out with the fix, after the same question Save asks (Logen 98fe1822).
        val firstPlan = RelayDraft.plan(next, ownRelay = "", ownInbox = "")
        RelaysFixDialog(added, fix, others = changes, accent = accent,
            noList = if (firstPlan.confirmable) Words.noListConfirm(firstPlan) else null,
            onConfirm = {
                val plan = RelayDraft.plan(next, ownRelay = "", ownInbox = "", confirmedNoList = firstPlan.confirmable)
                viewModel.fixAndPublish(next, confirmedNoList = firstPlan.confirmable)
                fixing = null
                onSaved(plan.relayListTags != null)
            },
            onDismiss = { fixing = null })
    }

    val plan = if (confirming) viewModel.plan() else null
    if (plan != null) {
        RelaySaveSheet(
            plan = plan,
            accent = accent,
            onSave = {
                viewModel.save()
                confirming = false
                onSaved(plan.relayListTags != null)
            },
            onDismiss = { confirming = false },
            onPublishFirstList = {
                viewModel.save(confirmedNoList = true)
                confirming = false
                onSaved(true)
            },
        )
    }

    if (leaving) {
        AlertDialog(
            onDismissRequest = { leaving = false },
            title = { Text(Words.discardTitle(changes)) },
            text = { Text(Words.DISCARD_BODY) },
            confirmButton = { TextButton(onClick = { leaving = false; onBack() }) { Text(Words.DISCARD, color = ErrorRed) } },
            dismissButton = { TextButton(onClick = { leaving = false }) { Text(Words.KEEP_EDITING) } },
        )
    }
}

/**
 * Recommended (plan §1.1 section 5): the starter relays not yet in all three lists (Add = all three), up to 3 relays
 * your follows post to (Add = Where you read), up to 2 well-known relays fastest from here (Add = Where your posts go
 * + Where you read). Hidden when there's nothing to add. Twin of web `RelaysRecommended.jsx`.
 */
private fun androidx.compose.foundation.lazy.LazyListScope.recommended(
    s: RelayDraft.State,
    follow: RelayMatrixViewModel.FollowInfo,
    results: Map<String, RelayProbeResult>,
    blocked: List<String>,
    accent: androidx.compose.ui.graphics.Color,
    locked: Boolean,
    viewModel: RelayMatrixViewModel,
) {
    val isBlocked = { url: String -> RelayBlocklist.isBlocked(url, blocked) }
    val starters = RelaysPageModel.starters(s, isBlocked)
    val taken = (s.draft.read + s.draft.write + s.draft.dms).map(RelayMatrix::key).toSet() +
        RelayMatrix.recommendedRelays.map(RelayMatrix::key)
    val people = follow.suggestions.filter { RelayMatrix.key(it.url) !in taken && results[RelayMatrix.key(it.url)] !is RelayProbeResult.Unreachable }
        .take(RelaysPageModel.FOLLOWS_SHOWN)
    val ms = results.mapNotNull { (k, r) -> (r as? RelayProbeResult.Answered)?.let { k to it.milliseconds } }.toMap()
    val quick = RelayMatrix.fastest(
        RelayMatrix.wellKnownRelays, ms, s.draft, blocked,
        RelayMatrix.recommendedRelays + people.map { it.url }, limit = RelaysPageModel.FAST_SHOWN,
    )
    if (starters.isEmpty() && people.isEmpty() && quick.isEmpty()) return
    item(key = "recH") { RelaysSectionHeader(Words.RECOMMENDED) }
    items(starters, key = { "rs$it" }) { url ->
        RelaysPickRow(url, Words.STARTER_SUB, badge = true, accent, locked) { viewModel.add(url, setOf(Job.WRITE, Job.READ, Job.DMS)) }
    }
    items(people, key = { "rp${it.url}" }) { p ->
        RelaysPickRow(p.url, Words.followsSub(p.follows), badge = false, accent, locked) { viewModel.add(p.url, setOf(Job.READ)) }
    }
    items(quick, key = { "rq$it" }) { url ->
        RelaysPickRow(url, Words.fastSub(ms.getValue(RelayMatrix.key(url))), badge = false, accent, locked) {
            viewModel.add(url, setOf(Job.WRITE, Job.READ))
        }
    }
    item(key = "recF") { RelaysNote(Words.RECOMMENDED_FOOTER) }
}
