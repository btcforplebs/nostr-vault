package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import com.nostrvault.data.model.groups.GroupJoin
import com.nostrvault.data.model.groups.GroupPreviewFacts
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * A group you're not in, opened from a link (one-tap Join part 1,
 * RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2): what it is (photo, name, about,
 * members, open or closed, people you follow in it) and one way in. Opening it
 * publishes nothing (GroupService.preview reads the relay's 39000-39002 and
 * signs nothing): the Join tap is the consent, because a join is a signed event.
 * - Open group: Join (one tap).
 * - Closed group, or one whose details the relay hides: Join with code (the
 *   link's code filled in) and Request to join. A request the relay took but no
 *   admin has approved stays as "Requested · waiting for an admin", with Cancel.
 * - Already in it, or let in now: the chat opens in its place.
 * Web twin: components/GroupPreview.jsx; Apple twin to come: GroupPreviewView.swift.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun GroupPreviewScreen(
    ref: GroupRef,
    /** The invite code the link carried. */
    initialCode: String?,
    onOpenChat: (GroupRef) -> Unit,
    onBack: () -> Unit,
    viewModel: GroupsViewModel = hiltViewModel(),
) {
    val entries by viewModel.entries.collectAsState()
    val states by viewModel.states.collectAsState()
    val profiles by viewModel.profiles.collectAsState()
    val follows by viewModel.follows.collectAsState()
    val requests by viewModel.requests.collectAsState()
    val state = states[ref]
    val facts = GroupPreviewFacts.of(ref, state?.info, state?.members, state?.metadataLoaded == true, state?.problem, follows)
    val requested = requests.any { it.ref(viewModel.allowLoopback) == ref }
    val acts = GroupPreviewFacts.actions(facts.kind, requested, viewModel.canSign)
    var code by rememberSaveable { mutableStateOf(initialCode.orEmpty()) }
    var busy by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    var cancelFailed by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val isMember = entries.any { it.ref == ref }

    DisposableEffect(ref) {
        val release = viewModel.groups.preview(ref)
        onDispose { release() }
    }
    // A member (already, or the relay just let us in): the chat is the page.
    LaunchedEffect(isMember) { if (isMember) onOpenChat(ref) }
    LaunchedEffect(facts.follows) { if (facts.follows.isNotEmpty()) viewModel.fetchProfiles(facts.follows) }

    fun join(what: String, withCode: String?) {
        busy = what
        failure = null
        scope.launch {
            val result = viewModel.groups.sending.join(ref, withCode?.trim()?.takeIf { it.isNotEmpty() })
            busy = null
            // Joined: the row appears and the chat opens. Requested: the waiting line shows.
            if (result is GroupJoin.State.Failed) failure = result.reason
        }
    }

    fun cancel() {
        busy = "cancel"
        failure = null
        cancelFailed = false
        scope.launch {
            val result = viewModel.groups.sending.cancelRequest(ref)
            busy = null
            if (result is GroupSend.State.Failed) { failure = result.reason; cancelFailed = true }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Group", fontSize = 17.sp, fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(NostrVaultIcons.Back, "Back", tint = LocalNostrVaultColors.current.primary) }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = WindowBackground, titleContentColor = PrimaryText),
            )
        },
        containerColor = WindowBackground,
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).imePadding().verticalScroll(rememberScrollState()).padding(16.dp)
                .testTag("group-preview"),
        ) {
            Column(
                Modifier.fillMaxWidth().background(SecondaryGroupedBg, RoundedCornerShape(12.dp)).padding(16.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    GroupPicture(facts.pictureUrl, 64.dp)
                    Spacer(Modifier.width(14.dp))
                    Column {
                        Text(facts.name, color = PrimaryText, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                        val flags = listOfNotNull(
                            when (facts.kind) {
                                GroupPreviewFacts.Kind.OPEN -> "Open"
                                GroupPreviewFacts.Kind.CLOSED -> "Closed"
                                GroupPreviewFacts.Kind.UNKNOWN -> null
                            },
                            "Private".takeIf { facts.isPrivate },
                        )
                        Text(
                            (listOf(ref.shareId) + flags).joinToString(" · "),
                            color = SecondaryText, fontSize = 12.sp, fontFamily = FontFamily.Monospace,
                        )
                    }
                }
                if (facts.about.isNotEmpty()) Text(facts.about, color = PrimaryText, fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp))
                when {
                    facts.loading -> Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 12.dp)) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Spacer(Modifier.width(8.dp))
                        Text("Loading the group's details…", color = SecondaryText, fontSize = 13.sp)
                    }
                    facts.kind == GroupPreviewFacts.Kind.UNKNOWN -> Text(
                        "The relay doesn't show this group's details to people outside it.",
                        color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 12.dp),
                    )
                }
                if (!facts.loading && facts.members != null) Text(GroupPreviewFacts.membersLine(facts.members), color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 10.dp))
                // Who is in it, against your web; or that the relay hides the list.
                // "Hidden by the relay" only once the relay is done (EOSE) with no member list, not while it is still coming.
                if (!facts.loading && (state?.members != null || state?.metadataLoaded == true)) GroupMemberWebWarning(state?.members?.map { it.pubkey }, viewModel)
                if (facts.followCount > 0) Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 10.dp)) {
                    facts.follows.forEach { pk ->
                        val p = profiles[pk]
                        AvatarImage(url = p?.pictureURL, pubkey = pk, size = 24.dp, displayName = p?.bestName)
                        Spacer(Modifier.width(4.dp))
                    }
                    Spacer(Modifier.width(4.dp))
                    Text(GroupPreviewFacts.followLine(facts.followCount), color = PrimaryText, fontSize = 13.sp)
                }
            }
            Spacer(Modifier.size(20.dp))
            val accent = LocalNostrVaultColors.current.primary
            val primary = ButtonDefaults.buttonColors(containerColor = accent)
            when {
                acts.readOnly -> {
                    Button(onClick = {}, enabled = false, modifier = Modifier.fillMaxWidth()) { Text("Join") }
                    Text(GroupSending.READ_ONLY, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
                }
                acts.waiting -> {
                    Text("Requested · waiting for an admin", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    Spacer(Modifier.size(10.dp))
                    OutlinedButton(onClick = ::cancel, enabled = busy == null, modifier = Modifier.fillMaxWidth()) {
                        Text(if (busy == "cancel") "Cancelling…" else "Cancel request")
                    }
                }
                acts.join -> Button(
                    onClick = { join("join", code) }, enabled = busy == null, colors = primary,
                    modifier = Modifier.fillMaxWidth().testTag("group-preview-join"),
                ) { Text(if (busy == "join") "Joining…" else "Join", fontWeight = FontWeight.SemiBold) }
                else -> {
                    OutlinedTextField(
                        value = code,
                        onValueChange = { code = it; failure = null },
                        placeholder = { Text("Invite code", color = SecondaryText) },
                        singleLine = true,
                        enabled = busy == null,
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                        colors = OutlinedTextFieldDefaults.colors(focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.size(8.dp))
                    Button(
                        onClick = { join("join", code) }, enabled = busy == null && code.isNotBlank(), colors = primary,
                        modifier = Modifier.fillMaxWidth().testTag("group-preview-join-code"),
                    ) { Text(if (busy == "join") "Joining…" else "Join with code", fontWeight = FontWeight.SemiBold) }
                    Spacer(Modifier.size(8.dp))
                    OutlinedButton(onClick = { join("request", null) }, enabled = busy == null, modifier = Modifier.fillMaxWidth()) {
                        Text(if (busy == "request") "Asking the relay…" else "Request to join")
                    }
                }
            }
            failure?.let { why ->
                Row(verticalAlignment = Alignment.Top, modifier = Modifier.padding(top = 12.dp)) {
                    Icon(NostrVaultIcons.Alert, null, tint = ErrorRed, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(why, color = ErrorRed, fontSize = 14.sp)
                }
                if (cancelFailed) OutlinedButton(
                    onClick = { viewModel.groups.requests.forget(ref); failure = null; cancelFailed = false },
                    modifier = Modifier.padding(top = 8.dp),
                ) { Text("Remove it from this list anyway") }
            }
        }
    }
}
