package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupMember
import com.nostrvault.data.model.groups.GroupMemberTree
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.launch

/**
 * A group's members in group info, as a read-only tree of who invited whom
 * (Logen 12-16). [GroupMemberTreeLoader] asks the relay (pyramid's NIP-86
 * `listallowedpubkeys`); until it answers, or when it can't (an account that
 * can't sign, another kind of relay, an error), the list is flat. Nothing here
 * adds anyone. A local key reads by itself; Amber or a bunker would ask each
 * time, so it waits for "Show who invited whom".
 * Apple twin: Views/Groups/GroupRelayMembersSection.swift; web: GroupMemberTree.jsx.
 */
@Composable
internal fun GroupMemberTreeSection(
    ref: GroupRef,
    members: List<GroupMember>?,
    loaded: Boolean,
    profiles: Map<String, FeedProfile>,
    viewModel: GroupsViewModel,
    onRemove: ((String) -> Unit)? = null,
) {
    val me = viewModel.groups.account
    val loader = viewModel.memberTree
    val mode = remember(me) { loader.mode(viewModel.canSign) }
    var inviters by remember(me, ref.relayUrl) { mutableStateOf(loader.cached(me, ref.relayUrl)) }
    var state by remember(me, ref.relayUrl) { mutableStateOf("") } // "" | "loading" | "failed"
    val scope = rememberCoroutineScope()
    val load: () -> Unit = {
        state = "loading"
        scope.launch {
            val got = loader.inviters(ref.relayUrl, me)
            inviters = got
            state = if (got == null) "failed" else ""
        }
    }
    LaunchedEffect(me, ref.relayUrl, mode) {
        if (mode == GroupMemberTreeLoader.Mode.AUTO && inviters == null) load()
    }

    if (members.isNullOrEmpty()) {
        if (loaded) Text(if (members == null) "Members hidden by the relay." else "None", color = SecondaryText)
        else CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        return
    }
    val roles = members.associate { it.pubkey to it.roles }
    val keys = members.map { it.pubkey }
    val known = inviters
    val rows = remember(keys, known) { if (known != null) GroupMemberTree.rows(keys, known) else GroupMemberTree.flatRows(keys) }
    val nameOf: (String) -> String = { viewModel.memberName(it, profiles) }
    LaunchedEffect(known) {
        // Someone named only as an inviter still needs a name on the "Invited by" line.
        if (known != null) viewModel.fetchProfiles(rows.flatMap { it.invitedBy }.filter { it !in keys }.distinct())
    }

    Column {
        rows.take(ROW_CAP).forEach { row ->
            val name = nameOf(row.pubkey)
            val line = if (known != null) GroupMemberTree.inviterLine(row, nameOf) else ""
            val profile = profiles[row.pubkey]
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .padding(start = (maxOf(row.depth - 1, 0) * 18).dp, top = 6.dp, bottom = 6.dp)
                    .semantics { if (row.parent.isNotEmpty()) contentDescription = "$name, invited by ${nameOf(row.parent)}" },
            ) {
                if (row.depth > 0) Text("↳", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.width(16.dp))
                AvatarImage(url = profile?.pictureURL, pubkey = row.pubkey, size = 28.dp, displayName = profile?.bestName)
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(name, color = PrimaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (line.isNotEmpty()) Text(line, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                roles[row.pubkey]?.takeIf { it.isNotEmpty() }?.let { Text(it.joinToString(", "), color = SecondaryText, fontSize = 12.sp) }
                if (onRemove != null && row.pubkey != me) Text(
                    "Remove", color = ErrorRed, fontSize = 13.sp,
                    modifier = Modifier.padding(start = 10.dp).clickable { onRemove(row.pubkey) }.padding(4.dp),
                )
            }
        }
        if (rows.size > ROW_CAP) Text("and ${rows.size - ROW_CAP} more", color = SecondaryText, fontSize = 13.sp)
        val note = when {
            state == "loading" && known == null -> "Loading who invited whom…"
            state == "failed" && mode == GroupMemberTreeLoader.Mode.ASK -> "This group's relay doesn't say who invited whom."
            known != null -> "Each person sits under the person who invited them."
            else -> null
        }
        note?.let { Text(it, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 6.dp)) }
        if (mode == GroupMemberTreeLoader.Mode.ASK && known == null && state != "loading") Text(
            "Show who invited whom",
            color = LocalNostrVaultColors.current.primary,
            fontSize = 14.sp,
            modifier = Modifier.padding(top = 6.dp).clickable { load() }.padding(vertical = 4.dp),
        )
    }
}

/** More rows than this end with "and N more". */
private const val ROW_CAP = 100
