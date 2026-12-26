package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupJoin
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupSend
import com.nostrvault.service.groups.GroupMuteRule
import com.nostrvault.service.groups.GroupMuteSetting
import com.nostrvault.service.groups.GroupSending
import com.nostrvault.service.groups.GroupService
import com.nostrvault.service.groups.GroupUnread
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.OnAccent
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import kotlinx.coroutines.launch

/**
 * The buttons under a group's name. In it: Open chat, notifications and share.
 * Not in it: one Join (the tap is the consent, since a join publishes), or for
 * an invite-only group Join with code and Request to join. A request no admin
 * has answered can be cancelled here. Leaving the page mid-join takes the join
 * back if it hasn't gone out. Apple twin: Views/Groups/GroupPageActions.swift.
 */
@Composable
internal fun GroupPageActions(
    ref: GroupRef,
    name: String,
    state: GroupService.GroupState?,
    isMember: Boolean,
    /** The invite code the link carried. */
    initialCode: String?,
    viewModel: GroupsViewModel,
    /** Open chat, and a join that let you in. */
    onOpenChat: () -> Unit,
) {
    val requests by viewModel.requests.collectAsState()
    val requested = requests.any { it.ref(viewModel.allowLoopback) == ref }
    var code by rememberSaveable { mutableStateOf(initialCode.orEmpty()) }
    var showingCode by rememberSaveable { mutableStateOf(initialCode != null) }
    var busy by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    var cancelFailed by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val canSign = viewModel.canSign
    val offer = GroupPage.offer(state?.info, state?.metadataLoaded == true, requested)

    fun act(block: suspend () -> Unit) {
        busy = true
        failure = null
        cancelFailed = false
        scope.launch { try { block() } finally { busy = false } }
    }
    fun join(with: String?) = act {
        // Requested: the waiting line shows by itself.
        when (val result = viewModel.groups.sending.join(ref, with?.trim()?.takeIf { it.isNotEmpty() })) {
            GroupJoin.State.Joined -> onOpenChat()
            is GroupJoin.State.Failed -> failure = result.reason
            else -> Unit
        }
    }
    fun cancel() = act {
        val result = viewModel.groups.sending.cancelRequest(ref)
        if (result is GroupSend.State.Failed) { failure = result.reason; cancelFailed = true }
    }

    Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
        when {
            isMember -> Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                OpenChatButton(ref, state, viewModel, onOpenChat, Modifier.weight(1f))
                MuteButton(ref, viewModel)
                ShareButton(ref, name, viewModel)
            }
            busy -> Row(
                horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().heightIn(min = 46.dp),
            ) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Text("One moment…", color = SecondaryText, modifier = Modifier.padding(start = 8.dp))
            }
            offer == GroupPage.Offer.WAITING -> {
                Text("Requested · waiting for an admin", color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                PageButton("Cancel request", filled = false, enabled = canSign, destructive = true, modifier = Modifier.fillMaxWidth(), onClick = ::cancel)
                if (cancelFailed) Text(
                    "Remove from this list anyway", color = ErrorRed, fontSize = 15.sp,
                    modifier = Modifier.clickable(role = Role.Button) { viewModel.groups.requests.forget(ref); failure = null; cancelFailed = false }.padding(vertical = 8.dp),
                )
            }
            offer == GroupPage.Offer.CODE_OR_REQUEST -> {
                if (showingCode) OutlinedTextField(
                    value = code,
                    onValueChange = { code = it; failure = null },
                    placeholder = { Text("Invite code", color = SecondaryText) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                    colors = OutlinedTextFieldDefaults.colors(focusedTextColor = PrimaryText, unfocusedTextColor = PrimaryText),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    PageButton(
                        "Join with code", icon = NostrVaultIcons.Key, enabled = canSign && !(showingCode && code.isBlank()),
                        modifier = Modifier.weight(1f).testTag("group-preview-join-code"),
                    ) { if (showingCode) join(code) else showingCode = true }
                    PageButton("Request to join", filled = false, enabled = canSign, modifier = Modifier.weight(1f)) { join(null) }
                }
            }
            else -> Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                PageButton("Join", enabled = canSign, modifier = Modifier.weight(1f).testTag("group-preview-join")) { join(initialCode) }
                ShareButton(ref, name, viewModel)
            }
        }
        val why = failure
        val line = when {
            isMember || why != null -> null
            !canSign -> GroupSending.READ_ONLY
            offer == GroupPage.Offer.WAITING -> "The group's relay has your request. The group shows up in your list once an admin lets you in."
            offer == GroupPage.Offer.CODE_OR_REQUEST -> "Request to join asks the admins without a code."
            else -> null
        }
        if (why != null) Text(why, color = ErrorRed, fontSize = 13.sp)
        if (line != null) Text(line, color = SecondaryText, fontSize = 13.sp)
    }
}

@Composable
private fun OpenChatButton(ref: GroupRef, state: GroupService.GroupState?, viewModel: GroupsViewModel, onClick: () -> Unit, modifier: Modifier) {
    val marks by viewModel.readState.marks.collectAsState()
    val new = remember(state?.messages, marks[ref]) { GroupUnread.newCount(state?.messages.orEmpty(), marks[ref]) }
    PageButton("Open chat", icon = NostrVaultIcons.Chat, badge = "$new new".takeIf { new > 0 }, modifier = modifier, onClick = onClick)
}

/** The page's wide buttons: solid, or tinted for the second choice. */
@Composable
private fun PageButton(
    text: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = null,
    badge: String? = null,
    filled: Boolean = true,
    enabled: Boolean = true,
    destructive: Boolean = false,
    onClick: () -> Unit,
) {
    val colors = LocalNostrVaultColors.current
    val ground = if (filled) colors.primary else colors.primary.copy(alpha = 0.14f)
    val ink = if (destructive) ErrorRed else if (filled) OnAccent else colors.primaryText
    Button(
        onClick = onClick, enabled = enabled, shape = CircleShape, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = ground, contentColor = ink,
            disabledContainerColor = ground.copy(alpha = ground.alpha * 0.45f), disabledContentColor = ink.copy(alpha = 0.45f),
        ),
        modifier = modifier.heightIn(min = 46.dp),
    ) {
        if (icon != null) Icon(icon, null, modifier = Modifier.padding(end = 7.dp).size(18.dp))
        Text(text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        if (badge != null) Text(
            badge, color = colors.primary, fontSize = 12.sp, fontWeight = FontWeight.Bold,
            modifier = Modifier.padding(start = 7.dp).background(OnAccent, CircleShape).padding(horizontal = 7.dp, vertical = 2.dp),
        )
    }
}

/** A round button beside Open chat or Join. */
@Composable
private fun RoundButton(icon: ImageVector, label: String, value: String? = null, onClick: () -> Unit) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier.size(48.dp).clip(CircleShape).background(TertiaryGroupedBg)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label; if (value != null) stateDescription = value },
    ) { Icon(icon, null, tint = PrimaryText, modifier = Modifier.size(20.dp)) }
}

@Composable
private fun MuteButton(ref: GroupRef, viewModel: GroupsViewModel) {
    val settings by viewModel.muteSettings.collectAsState()
    // Re-read when a timed mute lapses.
    val muted by viewModel.muted.collectAsState()
    var open by remember { mutableStateOf(false) }
    val now = System.currentTimeMillis() / 1000
    Box {
        RoundButton(groupMuteIcon(ref in muted, settings[ref], now), "Notifications", GroupMuteRule.label(settings[ref], now)) { open = true }
        GroupMuteMenu(expanded = open, current = settings[ref], onPick = { viewModel.mute.set(ref, it) }, onDismiss = { open = false })
    }
}

/** The bell, "@" for Mentions only, or the bell-slash. */
internal fun groupMuteIcon(muted: Boolean, setting: GroupMuteSetting?, now: Long): ImageVector = when {
    muted -> NostrVaultIcons.NotificationsMuted
    GroupMuteRule.effective(setting, now).mode == GroupMuteSetting.Mode.MENTIONS -> NostrVaultIcons.At
    else -> NostrVaultIcons.Notifications
}

@Composable
private fun ShareButton(ref: GroupRef, name: String, viewModel: GroupsViewModel) {
    val context = LocalContext.current
    RoundButton(NostrVaultIcons.Share, "Share group") { GroupShare.share(context, GroupShare.text(ref, name, viewModel)) }
}
